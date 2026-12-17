// WS2-0 audio pipeline spike (temporary, not product code):
// decode one imported file through AVSource -> AVDemuxer -> AudioCodec
// (API 20+ synchronous mode: Query/Get/Push, no callbacks) and report
// throughput as one log string. See docs/AUDIO_PIPELINE_DECISION.md.

#include <napi/native_api.h>
#include <cstring>
#include <algorithm>
#include <string>
#include <vector>
#include <sys/time.h>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <thread>
#include <ohaudio/native_audiostream_base.h>
#include <ohaudio/native_audiostreambuilder.h>
#include <ohaudio/native_audiorenderer.h>

#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avbuffer.h>

namespace {

constexpr int32_t DEMUX_BUF_SIZE = 1 << 20;
constexpr int64_t QUERY_IN_US = 100000;   // 100 ms per input-buffer wait
constexpr int64_t QUERY_OUT_US = 20000;   // 20 ms per output-buffer poll

double now_ms()
{
    struct timeval tv;
    gettimeofday(&tv, nullptr);
    return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

std::string RunProbe(int32_t fd, int64_t offset, int64_t size, int64_t maxMs,
    std::vector<uint8_t> *pcmResult = nullptr)
{
    OH_AVSource *source = OH_AVSource_CreateWithFD(fd, offset, size);
    if (source == nullptr) {
        return "err=1 stage=create_source";
    }
    OH_AVFormat *srcFormat = OH_AVSource_GetSourceFormat(source);
    int32_t trackCount = 0;
    if (srcFormat == nullptr ||
        !OH_AVFormat_GetIntValue(srcFormat, OH_MD_KEY_TRACK_COUNT, &trackCount) || trackCount == 0) {
        OH_AVSource_Destroy(source);
        return "err=1 stage=source_format";
    }
    OH_AVFormat *trackFormat = nullptr;
    uint32_t audioTrack = 0;
    for (uint32_t i = 0; i < trackCount && trackFormat == nullptr; i++) {
        OH_AVFormat *f = OH_AVSource_GetTrackFormat(source, i);
        if (f == nullptr) {
            continue;
        }
        int32_t type = -1;
        if (OH_AVFormat_GetIntValue(f, OH_MD_KEY_TRACK_TYPE, &type) && type == MEDIA_TYPE_AUD) {
            trackFormat = f;
            audioTrack = i;
        } else {
            OH_AVFormat_Destroy(f);
        }
    }
    if (trackFormat == nullptr) {
        OH_AVFormat_Destroy(srcFormat);
        OH_AVSource_Destroy(source);
        return "err=1 stage=no_audio_track";
    }
    const char *mime = nullptr;
    int32_t sr = 0;
    int32_t ch = 0;
    OH_AVFormat_GetStringValue(trackFormat, OH_MD_KEY_CODEC_MIME, &mime);
    OH_AVFormat_GetIntValue(trackFormat, OH_MD_KEY_AUD_SAMPLE_RATE, &sr);
    OH_AVFormat_GetIntValue(trackFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch);
    std::string mimeStr = mime != nullptr ? mime : "";

    // QueryInputBuffer/GetInputBuffer are legal only when sync mode is enabled
    // in the decoder's Configure format (API 20+).
    OH_AVFormat_SetIntValue(trackFormat, OH_MD_KEY_ENABLE_SYNC_MODE, 1);

    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    if (demuxer == nullptr || OH_AVDemuxer_SelectTrackByID(demuxer, audioTrack) != AV_ERR_OK) {
        OH_AVFormat_Destroy(trackFormat);
        OH_AVFormat_Destroy(srcFormat);
        OH_AVSource_Destroy(source);
        return "err=1 stage=demuxer mime=" + mimeStr;
    }
    // Synchronous mode: no OH_AudioCodec_RegisterCallback, so the codec
    // exposes its buffers through QueryInput/QueryOutputBuffer instead.
    OH_AVCodec *codec = OH_AudioCodec_CreateByMime(mimeStr.c_str(), false);
    if (codec == nullptr) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVFormat_Destroy(trackFormat);
        OH_AVFormat_Destroy(srcFormat);
        OH_AVSource_Destroy(source);
        return "err=1 stage=create_codec mime=" + mimeStr;
    }
    if (OH_AudioCodec_Configure(codec, trackFormat) != AV_ERR_OK ||
        OH_AudioCodec_Prepare(codec) != AV_ERR_OK) {
        OH_AudioCodec_Destroy(codec);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVFormat_Destroy(trackFormat);
        OH_AVFormat_Destroy(srcFormat);
        OH_AVSource_Destroy(source);
        return "err=1 stage=configure mime=" + mimeStr;
    }
    OH_AVBuffer *sample = OH_AVBuffer_Create(DEMUX_BUF_SIZE);
    if (sample == nullptr) {
        OH_AudioCodec_Destroy(codec);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVFormat_Destroy(trackFormat);
        OH_AVFormat_Destroy(srcFormat);
        OH_AVSource_Destroy(source);
        return "err=1 stage=buffer mime=" + mimeStr;
    }

    const double t0 = now_ms();
    bool inputEos = false;
    bool outputEos = false;
    bool capped = false;
    bool failed = false;
    const char *failStage = "none";
    int32_t failCode = 0;
    int64_t pcmBytes = 0;
    std::vector<uint8_t> pcm;
    int64_t maxOutPtsUs = 0;
    int32_t inPackets = 0;
    int32_t outPackets = 0;
    double firstOutMs = -1;
    const int64_t capUs = maxMs * 1000;
    OH_AVErrCode rc = OH_AudioCodec_Start(codec);
    if (rc != AV_ERR_OK) {
        failed = true;
        failStage = "start_codec";
        failCode = static_cast<int32_t>(rc);
    }

    const double wallBudgetMs = maxMs > 0 ? static_cast<double>(maxMs) + 2000.0 : 5000.0;
    while (!outputEos && !failed && now_ms() - t0 < wallBudgetMs) {
        if (!inputEos) {
            uint32_t idx = 0;
            rc = OH_AudioCodec_QueryInputBuffer(codec, &idx, QUERY_IN_US);
            if (rc == AV_ERR_OK) {
                OH_AVBuffer *inBuf = OH_AudioCodec_GetInputBuffer(codec, idx);
                if (inBuf == nullptr) {
                    failed = true;
                    failStage = "get_input";
                    failCode = -1;
                    break;
                }
                OH_AVCodecBufferAttr attr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
                if (OH_AVDemuxer_ReadSampleBuffer(demuxer, audioTrack, sample) == AV_ERR_OK) {
                    OH_AVCodecBufferAttr sAttr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
                    OH_AVBuffer_GetBufferAttr(sample, &sAttr);
                    if (capUs > 0 && sAttr.pts >= capUs) {
                        // Past the spike's cap: stop feeding, tell the decoder it is over.
                        attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
                        inputEos = true;
                        capped = true;
                    } else {
                        std::memcpy(OH_AVBuffer_GetAddr(inBuf), OH_AVBuffer_GetAddr(sample), sAttr.size);
                        attr = sAttr;
                        inPackets++;
                    }
                } else {
                    attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
                    inputEos = true;
                }
                OH_AVBuffer_SetBufferAttr(inBuf, &attr);
                rc = OH_AudioCodec_PushInputBuffer(codec, idx);
                if (rc != AV_ERR_OK) {
                    failed = true;
                    failStage = "push_input";
                    failCode = static_cast<int32_t>(rc);
                    break;
                }
            } else if (rc != AV_ERR_TRY_AGAIN_LATER) {
                failed = true;
                failStage = "query_input";
                failCode = static_cast<int32_t>(rc);
                break;
            }
        }
        // Drain whatever output is ready.
        for (;;) {
            uint32_t oidx = 0;
            rc = OH_AudioCodec_QueryOutputBuffer(codec, &oidx, inputEos ? QUERY_OUT_US * 5 : QUERY_OUT_US);
            if (rc == AV_ERR_STREAM_CHANGED) {
                OH_AVFormat *outFormat = OH_AudioCodec_GetOutputDescription(codec);
                if (outFormat != nullptr) {
                    int32_t outSr = 0;
                    int32_t outCh = 0;
                    int32_t outSample = 0;
                    OH_AVFormat_GetIntValue(outFormat, OH_MD_KEY_AUD_SAMPLE_RATE, &outSr);
                    OH_AVFormat_GetIntValue(outFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, &outCh);
                    OH_AVFormat_GetIntValue(outFormat, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, &outSample);
                    OH_AVFormat_Destroy(outFormat);
                    sr = outSr > 0 ? outSr : sr;
                    ch = outCh > 0 ? outCh : ch;
                }
                continue;
            }
            if (rc == AV_ERR_TRY_AGAIN_LATER) {
                break;
            }
            if (rc != AV_ERR_OK) {
                failed = true;
                failStage = "query_output";
                failCode = static_cast<int32_t>(rc);
                break;
            }
            if (firstOutMs < 0) {
                firstOutMs = now_ms() - t0;
            }
            OH_AVBuffer *outBuf = OH_AudioCodec_GetOutputBuffer(codec, oidx);
            if (outBuf == nullptr) {
                failed = true;
                failStage = "get_output";
                failCode = -1;
                break;
            }
            OH_AVCodecBufferAttr oAttr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
            OH_AVBuffer_GetBufferAttr(outBuf, &oAttr);
            pcmBytes += oAttr.size;
            if (oAttr.size > 0 && pcm.size() < 512 * 1024) {
                const uint8_t *bytes = static_cast<const uint8_t *>(OH_AVBuffer_GetAddr(outBuf));
                const size_t keep = std::min(static_cast<size_t>(oAttr.size), 512 * 1024 - pcm.size());
                pcm.insert(pcm.end(), bytes, bytes + keep);
            }
            if (oAttr.pts > maxOutPtsUs) {
                maxOutPtsUs = oAttr.pts;
            }
            outPackets++;
            const bool eos = (oAttr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
            OH_AudioCodec_FreeOutputBuffer(codec, oidx);
            if (eos) {
                outputEos = true;
                break;
            }
        }
    }
    const double wallMs = now_ms() - t0;
    const int64_t decodedMs = maxOutPtsUs / 1000;
    OH_AudioCodec_Stop(codec);
    OH_AudioCodec_Destroy(codec);
    OH_AVBuffer_Destroy(sample);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVFormat_Destroy(trackFormat);
    OH_AVFormat_Destroy(srcFormat);
    OH_AVSource_Destroy(source);

    char buf[512];
    if (snprintf(buf, sizeof(buf),
        "ok mime=%s sr=%d ch=%d decodedMs=%lld wallMs=%.0f rtFactor=%.1f pcmMB=%.2f "
        "inPackets=%d outPackets=%d firstOutMs=%.1f eos=%d capped=%d failed=%d failStage=%s failCode=%d",
        mimeStr.c_str(), sr, ch, static_cast<long long>(decodedMs), wallMs,
        wallMs > 0 ? decodedMs / wallMs : 0.0, pcmBytes / 1048576.0,
        inPackets, outPackets, firstOutMs, outputEos ? 1 : 0, capped ? 1 : 0,
        failed ? 1 : 0, failStage, failCode) < 0) {
        return "err=1 stage=snprintf";
    }
    if (pcmResult != nullptr) {
        *pcmResult = std::move(pcm);
    }
    return std::string(buf);
}

napi_value Probe(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t fd = 0;
    int64_t offset = 0;
    int64_t size = 0;
    int64_t maxMs = 30000;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &fd);
    }
    if (argc > 1) {
        napi_get_value_int64(env, args[1], &offset);
    }
    if (argc > 2) {
        napi_get_value_int64(env, args[2], &size);
    }
    if (argc > 3) {
        napi_get_value_int64(env, args[3], &maxMs);
    }
    const std::string result = RunProbe(fd, offset, size, maxMs);
    napi_value out = nullptr;
    napi_create_string_utf8(env, result.c_str(), result.size(), &out);
    return out;
}

struct AsyncProbe {
    napi_env env;
    napi_async_work work;
    napi_deferred deferred;
    int32_t fd;
    int64_t offset;
    int64_t size;
    int64_t maxMs;
    std::string result;
    std::vector<uint8_t> pcm;
};

void ProbeExecute(napi_env, void *data)
{
    auto *job = static_cast<AsyncProbe *>(data);
    job->result = RunProbe(job->fd, job->offset, job->size, job->maxMs, &job->pcm);
}

void ProbeComplete(napi_env env, napi_status status, void *data)
{
    auto *job = static_cast<AsyncProbe *>(data);
    napi_value value = nullptr;
    if (status == napi_ok) {
        napi_value stats = nullptr;
        napi_value buffer = nullptr;
        napi_value pcm = nullptr;
        void *data = nullptr;
        napi_create_string_utf8(env, job->result.c_str(), job->result.size(), &stats);
        napi_create_arraybuffer(env, job->pcm.size(), &data, &buffer);
        if (data != nullptr && !job->pcm.empty()) {
            std::memcpy(data, job->pcm.data(), job->pcm.size());
        }
        napi_create_typedarray(env, napi_uint8_array, job->pcm.size(), buffer, 0, &pcm);
        napi_create_object(env, &value);
        napi_set_named_property(env, value, "stats", stats);
        napi_set_named_property(env, value, "pcm", pcm);
        napi_resolve_deferred(env, job->deferred, value);
    } else {
        napi_value error = nullptr;
        napi_create_string_utf8(env, "async decode probe failed", NAPI_AUTO_LENGTH, &error);
        napi_reject_deferred(env, job->deferred, error);
    }
    napi_delete_async_work(env, job->work);
    delete job;
}

napi_value ProbeAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    auto *job = new AsyncProbe{env, nullptr, nullptr, 0, 0, 0, 1000, {}};
    if (argc > 0) napi_get_value_int32(env, args[0], &job->fd);
    if (argc > 1) napi_get_value_int64(env, args[1], &job->offset);
    if (argc > 2) napi_get_value_int64(env, args[2], &job->size);
    if (argc > 3) napi_get_value_int64(env, args[3], &job->maxMs);
    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "audioprobe:decode", NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(env, nullptr, resourceName, ProbeExecute, ProbeComplete, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

// ------------------------------------------------------------ streaming decoder
// WS2-2: one background thread per open file demuxes + decodes (API 20 sync
// mode) into a bounded PCM ring; ArkTS pulls S16LE chunks out with streamRead
// and feeds AudioRenderer. Seek flushes the codec and the ring.

struct Stream {
    // ---- DSP parameters + filter state (guarded by dspMu; the write callback
    // holds it for the length of one buffer).
    std::mutex dspMu;
    double gainL = 1.0;
    double gainR = 1.0;
    int widthMode = 0;
    double wa = 1.0;
    double wb = 0.0;
    int xfOn = 0;
    double loA0 = 0.0;
    double loB1 = 0.0;
    double hiA0 = 0.0;
    double hiA1 = 0.0;
    double hiB1 = 0.0;
    double tubeDrive = 0.0;
    int eqActive = 0;
    double preamp = 1.0;
    int eqBands = 0;
    static const int kMaxBands = 16;
    double b0[kMaxBands] = {0};
    double b1[kMaxBands] = {0};
    double b2[kMaxBands] = {0};
    double a1[kMaxBands] = {0};
    double a2[kMaxBands] = {0};
    double z0L[kMaxBands] = {0};
    double z1L[kMaxBands] = {0};
    double z0R[kMaxBands] = {0};
    double z1R[kMaxBands] = {0};
    double xLo0 = 0.0;
    double xLo1 = 0.0;
    double xHi0 = 0.0;
    double xHi1 = 0.0;
    double xIn0 = 0.0;
    double xIn1 = 0.0;
    int fadeActive = 0;
    double fadePos = 0.0;
    double fadeTotal = 0.0;

    // ---- native renderer + position
    OH_AudioStreamBuilder *builder = nullptr;
    OH_AudioRenderer *renderer = nullptr;
    std::atomic<uint64_t> renderedFrames{0};
    std::atomic<int64_t> anchorMs{0};
    std::atomic<uint64_t> underrunBytes{0};
    std::atomic<int> rendererRunning{0};

    OH_AVSource *source = nullptr;
    OH_AVFormat *srcFormat = nullptr;
    OH_AVFormat *trackFormat = nullptr;
    OH_AVDemuxer *demuxer = nullptr;
    OH_AVCodec *codec = nullptr;
    OH_AVBuffer *sample = nullptr;
    uint32_t audioTrack = 0;
    int32_t rate = 44100;
    int32_t channels = 2;
    int32_t fmt = 1;  // decoder output sample format (S16LE=1)
    double durationMs = 0;

    std::mutex mu;
    std::condition_variable cv;
    std::vector<uint8_t> ring;
    size_t cap = 0;
    size_t rd = 0;
    size_t wr = 0;
    size_t count = 0;
    bool eos = false;
    bool seeking = false;
    bool failed = false;
    std::string errStage;
    int32_t errCode = 0;
    int64_t decodedBytes = 0;
    std::atomic<bool> stop{false};
    std::atomic<int64_t> seekReq{-1};
    std::thread worker;
};

std::mutex gStreamsMu;
std::map<int32_t, std::shared_ptr<Stream>> gStreams;
int32_t gNextHandle = 1;

void StreamFail(Stream *st, const char *stage, int32_t code)
{
    std::lock_guard<std::mutex> lk(st->mu);
    if (!st->failed) {
        st->failed = true;
        st->errStage = stage;
        st->errCode = code;
    }
    st->cv.notify_all();
}

void RingWrite(Stream *st, const uint8_t *data, size_t len)
{
    std::unique_lock<std::mutex> lk(st->mu);
    while (len > 0) {
        st->cv.wait(lk, [&] {
            return st->stop.load() || st->seekReq.load() >= 0 || st->failed ||
                st->seeking || st->count < st->cap;
        });
        if (st->stop.load() || st->seekReq.load() >= 0 || st->failed || st->seeking) {
            return;
        }
        const size_t room = st->cap - st->count;
        const size_t take = std::min(room, len);
        const size_t first = std::min(take, st->cap - st->wr);
        std::memcpy(st->ring.data() + st->wr, data, first);
        if (take > first) {
            std::memcpy(st->ring.data(), data + first, take - first);
        }
        st->wr = (st->wr + take) % st->cap;
        st->count += take;
        data += take;
        len -= take;
        st->decodedBytes += static_cast<int64_t>(take);
    }
}

// Decoder output -> interleaved S16LE (the format AudioRenderer is configured with).
void WritePcmConverted(Stream *st, const uint8_t *src, size_t size)
{
    int32_t fmt = 1;
    int32_t ch = 2;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        fmt = st->fmt;
        ch = st->channels > 0 ? st->channels : 1;
    }
    size_t bps = 2;
    if (fmt == 0) {
        bps = 1;
    } else if (fmt == 1) {
        bps = 2;
    } else if (fmt == 2) {
        bps = 3;
    } else if (fmt == 3 || fmt == 4) {
        bps = 4;
    } else {
        fmt = 1;
        bps = 2;
    }
    const size_t samples = size / bps;
    if (samples == 0) {
        return;
    }
    std::vector<int16_t> out(samples);
    if (fmt == 1) {
        std::memcpy(out.data(), src, samples * 2);
    } else if (fmt == 0) {
        for (size_t i = 0; i < samples; i++) {
            out[i] = static_cast<int16_t>((static_cast<int32_t>(src[i]) - 128) << 8);
        }
    } else if (fmt == 2) {
        for (size_t i = 0; i < samples; i++) {
            const size_t o = i * 3;
            int32_t v = static_cast<int32_t>(src[o]) | (static_cast<int32_t>(src[o + 1]) << 8) |
                (static_cast<int32_t>(src[o + 2]) << 16);
            v = (v << 8) >> 8;
            out[i] = static_cast<int16_t>(v >> 8);
        }
    } else if (fmt == 3) {
        for (size_t i = 0; i < samples; i++) {
            int32_t v = 0;
            std::memcpy(&v, src + i * 4, 4);
            out[i] = static_cast<int16_t>(v >> 16);
        }
    } else {
        for (size_t i = 0; i < samples; i++) {
            float f = 0.0f;
            std::memcpy(&f, src + i * 4, 4);
            if (f > 1.0f) {
                f = 1.0f;
            } else if (f < -1.0f) {
                f = -1.0f;
            }
            out[i] = static_cast<int16_t>(std::lrintf(f * 32767.0f));
        }
    }
    (void)ch;
    RingWrite(st, reinterpret_cast<const uint8_t *>(out.data()), out.size() * sizeof(int16_t));
}

// Native renderer callback: pulls decoded PCM straight out of the ring, runs the
// ported chain (eq -> gain/balance -> width -> crossfeed -> tube -> fade) and
// fills the device buffer. Runs on the audio thread, independent of the JS
// main thread.
OH_AudioData_Callback_Result OnRendererWriteData(OH_AudioRenderer *renderer, void *userData,
    void *audioData, int32_t audioDataSize)
{
    (void)renderer;
    Stream *st = static_cast<Stream *>(userData);
    uint8_t *dst = static_cast<uint8_t *>(audioData);
    if (audioDataSize <= 0) {
        return AUDIO_DATA_CALLBACK_RESULT_VALID;
    }
    const int32_t ch = st->channels == 1 ? 1 : 2;
    const size_t frameBytes = static_cast<size_t>(2 * ch);
    const size_t wantFrames = static_cast<size_t>(audioDataSize) / frameBytes;
    const size_t wantBytes = wantFrames * frameBytes;
    size_t got = 0;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (!st->seeking && st->count > 0) {
            got = std::min(st->count, wantBytes);
            got -= got % frameBytes;
            const size_t first = std::min(got, st->cap - st->rd);
            std::memcpy(dst, st->ring.data() + st->rd, first);
            if (got > first) {
                std::memcpy(dst + first, st->ring.data(), got - first);
            }
            st->rd = (st->rd + got) % st->cap;
            st->count -= got;
            st->cv.notify_all();
        }
    }
    if (got < wantBytes) {
        std::memset(dst + got, 0, wantBytes - got);
        st->underrunBytes.store(st->underrunBytes.load() + (wantBytes - got));
    }
    const size_t frames = wantFrames;
    std::lock_guard<std::mutex> lk(st->dspMu);
    for (size_t i = 0; i < frames; i++) {
        int16_t sl = 0;
        int16_t sr16 = 0;
        std::memcpy(&sl, dst + i * frameBytes, 2);
        if (ch == 2) {
            std::memcpy(&sr16, dst + i * frameBytes + 2, 2);
        }
        double l = static_cast<double>(sl) / 32768.0;
        double r = ch == 2 ? static_cast<double>(sr16) / 32768.0 : l;
        if (st->eqActive) {
            const double p = st->preamp;
            l *= p;
            r *= p;
            for (int b = 0; b < st->eqBands; b++) {
                double y = st->b0[b] * l + st->z0L[b];
                st->z0L[b] = st->b1[b] * l - st->a1[b] * y + st->z1L[b];
                st->z1L[b] = st->b2[b] * l - st->a2[b] * y;
                l = y;
                double yr = st->b0[b] * r + st->z0R[b];
                st->z0R[b] = st->b1[b] * r - st->a1[b] * yr + st->z1R[b];
                st->z1R[b] = st->b2[b] * r - st->a2[b] * yr;
                r = yr;
            }
            l = std::max(-1.0, std::min(1.0, l));
            r = std::max(-1.0, std::min(1.0, r));
        }
        if (ch == 2) {
            l *= st->gainL;
            r *= st->gainR;
            if (st->widthMode) {
                const double nl = st->wa * l + st->wb * r;
                const double nr = st->wb * l + st->wa * r;
                l = nl;
                r = nr;
            }
            if (st->xfOn) {
                const double lo0 = st->loA0 * l + st->loB1 * st->xLo0;
                const double lo1 = st->loA0 * r + st->loB1 * st->xLo1;
                const double hi0 = st->hiA0 * l + st->hiA1 * st->xIn0 + st->hiB1 * st->xHi0;
                const double hi1 = st->hiA0 * r + st->hiA1 * st->xIn1 + st->hiB1 * st->xHi1;
                st->xLo0 = lo0;
                st->xLo1 = lo1;
                st->xHi0 = hi0;
                st->xHi1 = hi1;
                st->xIn0 = l;
                st->xIn1 = r;
                l = hi0 + lo1;
                r = hi1 + lo0;
            }
            if (st->tubeDrive > 0.0) {
                const double d = st->tubeDrive;
                l = std::tanh(l * d) / d;
                r = std::tanh(r * d) / d;
            }
        } else {
            l *= st->gainL;
        }
        if (st->fadeActive) {
            double g = st->fadeTotal > 0.0 ? st->fadePos / st->fadeTotal : 1.0;
            if (g >= 1.0) {
                g = 1.0;
                st->fadeActive = 0;
            }
            st->fadePos += 1.0;
            l *= g;
            r *= g;
        }
        l = std::max(-1.0, std::min(1.0, l));
        const int16_t ol = static_cast<int16_t>(std::lrint(l * 32767.0));
        std::memcpy(dst + i * frameBytes, &ol, 2);
        if (ch == 2) {
            r = std::max(-1.0, std::min(1.0, r));
            const int16_t orr = static_cast<int16_t>(std::lrint(r * 32767.0));
            std::memcpy(dst + i * frameBytes + 2, &orr, 2);
        }
    }
    st->renderedFrames.fetch_add(frames);
    return AUDIO_DATA_CALLBACK_RESULT_VALID;
}

void StreamLoop(std::shared_ptr<Stream> st)
{
    OH_AVErrCode rc = OH_AudioCodec_Start(st->codec);
    if (rc != AV_ERR_OK) {
        StreamFail(st.get(), "start_codec", static_cast<int32_t>(rc));
        return;
    }
    bool inputEos = false;
    bool outputEos = false;
    while (!st->stop.load()) {
        const int64_t seekTo = st->seekReq.exchange(-1);
        if (seekTo >= 0) {
            if (OH_AVDemuxer_SeekToTime(st->demuxer, seekTo, SEEK_MODE_PREVIOUS_SYNC) != AV_ERR_OK) {
                OH_AVDemuxer_SeekToTime(st->demuxer, seekTo, SEEK_MODE_CLOSEST_SYNC);
            }
            const OH_AVErrCode frc = OH_AudioCodec_Flush(st->codec);
            if (frc != AV_ERR_OK) {
                OH_AudioCodec_Stop(st->codec);
                OH_AudioCodec_Flush(st->codec);
                OH_AudioCodec_Start(st->codec);
            } else {
                OH_AudioCodec_Start(st->codec);
            }
            inputEos = false;
            outputEos = false;
            std::lock_guard<std::mutex> lk(st->mu);
            st->eos = false;
            st->seeking = false;
            st->decodedBytes = 0;
            st->cv.notify_all();
            continue;
        }
        if (st->failed) {
            break;
        }
        if (outputEos) {
            std::unique_lock<std::mutex> lk(st->mu);
            st->cv.wait_for(lk, std::chrono::milliseconds(50));
            continue;
        }
        if (!inputEos) {
            uint32_t idx = 0;
            const OH_AVErrCode q = OH_AudioCodec_QueryInputBuffer(st->codec, &idx, 20000);
            if (q == AV_ERR_OK) {
                OH_AVBuffer *inBuf = OH_AudioCodec_GetInputBuffer(st->codec, idx);
                if (inBuf == nullptr) {
                    StreamFail(st.get(), "get_input", -1);
                    break;
                }
                OH_AVCodecBufferAttr attr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
                if (OH_AVDemuxer_ReadSampleBuffer(st->demuxer, st->audioTrack, st->sample) == AV_ERR_OK) {
                    OH_AVCodecBufferAttr sAttr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
                    OH_AVBuffer_GetBufferAttr(st->sample, &sAttr);
                    if (sAttr.size > DEMUX_BUF_SIZE) {
                        sAttr.size = DEMUX_BUF_SIZE;
                    }
                    std::memcpy(OH_AVBuffer_GetAddr(inBuf), OH_AVBuffer_GetAddr(st->sample),
                        static_cast<size_t>(sAttr.size));
                    attr = sAttr;
                } else {
                    attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
                    inputEos = true;
                }
                OH_AVBuffer_SetBufferAttr(inBuf, &attr);
                const OH_AVErrCode p = OH_AudioCodec_PushInputBuffer(st->codec, idx);
                if (p != AV_ERR_OK) {
                    StreamFail(st.get(), "push_input", static_cast<int32_t>(p));
                    break;
                }
            } else if (q == AV_ERR_INVALID_STATE) {
                OH_AudioCodec_Stop(st->codec);
                OH_AudioCodec_Flush(st->codec);
                OH_AudioCodec_Start(st->codec);
            } else if (q != AV_ERR_TRY_AGAIN_LATER) {
                StreamFail(st.get(), "query_input", static_cast<int32_t>(q));
                break;
            }
        }
        for (;;) {
            if (st->stop.load() || st->failed) {
                break;
            }
            uint32_t oidx = 0;
            const OH_AVErrCode q = OH_AudioCodec_QueryOutputBuffer(st->codec, &oidx,
                inputEos ? 20000 : 5000);
            if (q == AV_ERR_STREAM_CHANGED) {
                OH_AVFormat *of = OH_AudioCodec_GetOutputDescription(st->codec);
                if (of != nullptr) {
                    int32_t osr = 0;
                    int32_t och = 0;
                    int32_t ofmt = 0;
                    OH_AVFormat_GetIntValue(of, OH_MD_KEY_AUD_SAMPLE_RATE, &osr);
                    OH_AVFormat_GetIntValue(of, OH_MD_KEY_AUD_CHANNEL_COUNT, &och);
                    OH_AVFormat_GetIntValue(of, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, &ofmt);
                    OH_AVFormat_Destroy(of);
                    std::lock_guard<std::mutex> lk(st->mu);
                    if (osr > 0) {
                        st->rate = osr;
                    }
                    if (och > 0) {
                        st->channels = och;
                    }
                    if (ofmt > 0) {
                        st->fmt = ofmt;
                    }
                }
                continue;
            }
            if (q == AV_ERR_TRY_AGAIN_LATER) {
                break;
            }
            if (q == AV_ERR_INVALID_STATE) {
                OH_AudioCodec_Stop(st->codec);
                OH_AudioCodec_Flush(st->codec);
                OH_AudioCodec_Start(st->codec);
                break;
            }
            if (q != AV_ERR_OK) {
                StreamFail(st.get(), "query_output", static_cast<int32_t>(q));
                break;
            }
            OH_AVBuffer *outBuf = OH_AudioCodec_GetOutputBuffer(st->codec, oidx);
            if (outBuf == nullptr) {
                StreamFail(st.get(), "get_output", -1);
                break;
            }
            OH_AVCodecBufferAttr oAttr = {0, 0, 0, AVCODEC_BUFFER_FLAGS_NONE};
            OH_AVBuffer_GetBufferAttr(outBuf, &oAttr);
            if (oAttr.size > 0) {
                const uint8_t *bytes = static_cast<const uint8_t *>(OH_AVBuffer_GetAddr(outBuf));
                WritePcmConverted(st.get(), bytes, static_cast<size_t>(oAttr.size));
            }
            const bool eosFlag = (oAttr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
            OH_AudioCodec_FreeOutputBuffer(st->codec, oidx);
            if (eosFlag) {
                {
                    std::lock_guard<std::mutex> lk(st->mu);
                    st->eos = true;
                    st->cv.notify_all();
                }
                outputEos = true;
                break;
            }
        }
    }
}

std::shared_ptr<Stream> CleanupOpenFailure(const std::shared_ptr<Stream> &st)
{
    if (st->renderer != nullptr) {
        OH_AudioRenderer_Release(st->renderer);
    }
    if (st->builder != nullptr) {
        OH_AudioStreamBuilder_Destroy(st->builder);
    }
    if (st->codec != nullptr) {
        OH_AudioCodec_Destroy(st->codec);
    }
    if (st->sample != nullptr) {
        OH_AVBuffer_Destroy(st->sample);
    }
    if (st->demuxer != nullptr) {
        OH_AVDemuxer_Destroy(st->demuxer);
    }
    if (st->trackFormat != nullptr) {
        OH_AVFormat_Destroy(st->trackFormat);
    }
    if (st->srcFormat != nullptr) {
        OH_AVFormat_Destroy(st->srcFormat);
    }
    if (st->source != nullptr) {
        OH_AVSource_Destroy(st->source);
    }
    return nullptr;
}

std::shared_ptr<Stream> OpenStreamNative(int32_t fd, int64_t offset, int64_t size,
    std::string *errOut)
{
    auto st = std::make_shared<Stream>();
    st->source = OH_AVSource_CreateWithFD(fd, offset, size);
    if (st->source == nullptr) {
        *errOut = "create_source";
        return nullptr;
    }
    st->srcFormat = OH_AVSource_GetSourceFormat(st->source);
    int32_t trackCount = 0;
    if (st->srcFormat == nullptr ||
        !OH_AVFormat_GetIntValue(st->srcFormat, OH_MD_KEY_TRACK_COUNT, &trackCount) || trackCount == 0) {
        *errOut = "source_format";
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    int64_t durUs = 0;
    if (OH_AVFormat_GetLongValue(st->srcFormat, OH_MD_KEY_DURATION, &durUs)) {
        st->durationMs = durUs / 1000.0;
    }
    for (uint32_t i = 0; i < static_cast<uint32_t>(trackCount) && st->trackFormat == nullptr; i++) {
        OH_AVFormat *f = OH_AVSource_GetTrackFormat(st->source, i);
        if (f == nullptr) {
            continue;
        }
        int32_t type = -1;
        if (OH_AVFormat_GetIntValue(f, OH_MD_KEY_TRACK_TYPE, &type) && type == MEDIA_TYPE_AUD) {
            st->trackFormat = f;
            st->audioTrack = i;
        } else {
            OH_AVFormat_Destroy(f);
        }
    }
    if (st->trackFormat == nullptr) {
        *errOut = "no_audio_track";
        OH_AVFormat_Destroy(st->srcFormat);
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    const char *mime = nullptr;
    int32_t sr = 0;
    int32_t ch = 0;
    OH_AVFormat_GetStringValue(st->trackFormat, OH_MD_KEY_CODEC_MIME, &mime);
    OH_AVFormat_GetIntValue(st->trackFormat, OH_MD_KEY_AUD_SAMPLE_RATE, &sr);
    OH_AVFormat_GetIntValue(st->trackFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch);
    const std::string mimeStr = mime != nullptr ? mime : "";
    if (sr > 0) {
        st->rate = sr;
    }
    if (ch > 0) {
        st->channels = ch;
    }
    OH_AVFormat_SetIntValue(st->trackFormat, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
    st->demuxer = OH_AVDemuxer_CreateWithSource(st->source);
    if (st->demuxer == nullptr ||
        OH_AVDemuxer_SelectTrackByID(st->demuxer, st->audioTrack) != AV_ERR_OK) {
        *errOut = "demuxer:" + mimeStr;
        if (st->demuxer != nullptr) {
            OH_AVDemuxer_Destroy(st->demuxer);
        }
        OH_AVFormat_Destroy(st->trackFormat);
        OH_AVFormat_Destroy(st->srcFormat);
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    st->codec = OH_AudioCodec_CreateByMime(mimeStr.c_str(), false);
    if (st->codec == nullptr) {
        *errOut = "create_codec:" + mimeStr;
        OH_AVDemuxer_Destroy(st->demuxer);
        OH_AVFormat_Destroy(st->trackFormat);
        OH_AVFormat_Destroy(st->srcFormat);
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    if (OH_AudioCodec_Configure(st->codec, st->trackFormat) != AV_ERR_OK ||
        OH_AudioCodec_Prepare(st->codec) != AV_ERR_OK) {
        *errOut = "configure:" + mimeStr;
        OH_AudioCodec_Destroy(st->codec);
        OH_AVDemuxer_Destroy(st->demuxer);
        OH_AVFormat_Destroy(st->trackFormat);
        OH_AVFormat_Destroy(st->srcFormat);
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    st->sample = OH_AVBuffer_Create(DEMUX_BUF_SIZE);
    if (st->sample == nullptr) {
        *errOut = "buffer:" + mimeStr;
        OH_AudioCodec_Destroy(st->codec);
        OH_AVDemuxer_Destroy(st->demuxer);
        OH_AVFormat_Destroy(st->trackFormat);
        OH_AVFormat_Destroy(st->srcFormat);
        OH_AVSource_Destroy(st->source);
        return nullptr;
    }
    st->cap = 2 * 1024 * 1024;
    st->ring.resize(st->cap);
    // Native renderer: S16LE at the track's rate/channels; the write callback
    // reads the ring directly. Its thread is independent of the JS main thread.
    OH_AudioStream_Result ar = OH_AudioStreamBuilder_Create(&st->builder, AUDIOSTREAM_TYPE_RENDERER);
    if (ar != AUDIOSTREAM_SUCCESS) {
        *errOut = "builder_create";
        return CleanupOpenFailure(st);
    }
    OH_AudioStreamBuilder_SetSamplingRate(st->builder, st->rate);
    OH_AudioStreamBuilder_SetChannelCount(st->builder, st->channels);
    OH_AudioStreamBuilder_SetSampleFormat(st->builder, AUDIOSTREAM_SAMPLE_S16LE);
    OH_AudioStreamBuilder_SetEncodingType(st->builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
    OH_AudioStreamBuilder_SetRendererInfo(st->builder, AUDIOSTREAM_USAGE_MUSIC);
    OH_AudioStreamBuilder_SetRendererWriteDataCallback(st->builder, OnRendererWriteData, st.get());
    ar = OH_AudioStreamBuilder_GenerateRenderer(st->builder, &st->renderer);
    if (ar != AUDIOSTREAM_SUCCESS || st->renderer == nullptr) {
        *errOut = "generate_renderer";
        return CleanupOpenFailure(st);
    }
    OH_AudioRenderer_SetVolume(st->renderer, 1.0f);
    return st;
}

void CloseStreamNative(const std::shared_ptr<Stream> &st)
{
    st->stop.store(true);
    {
        std::lock_guard<std::mutex> lk(st->mu);
        st->cv.notify_all();
    }
    if (st->worker.joinable()) {
        st->worker.join();
    }
    if (st->renderer != nullptr) {
        OH_AudioRenderer_Stop(st->renderer);
        OH_AudioRenderer_Release(st->renderer);
    }
    if (st->builder != nullptr) {
        OH_AudioStreamBuilder_Destroy(st->builder);
    }
    if (st->codec != nullptr) {
        OH_AudioCodec_Stop(st->codec);
        OH_AudioCodec_Destroy(st->codec);
    }
    if (st->sample != nullptr) {
        OH_AVBuffer_Destroy(st->sample);
    }
    if (st->demuxer != nullptr) {
        OH_AVDemuxer_Destroy(st->demuxer);
    }
    if (st->trackFormat != nullptr) {
        OH_AVFormat_Destroy(st->trackFormat);
    }
    if (st->srcFormat != nullptr) {
        OH_AVFormat_Destroy(st->srcFormat);
    }
    if (st->source != nullptr) {
        OH_AVSource_Destroy(st->source);
    }
}

std::shared_ptr<Stream> FindStream(int32_t handle)
{
    std::lock_guard<std::mutex> lk(gStreamsMu);
    auto it = gStreams.find(handle);
    return it == gStreams.end() ? nullptr : it->second;
}

napi_value OpenStreamNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t fd = -1;
    int64_t offset = 0;
    int64_t size = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &fd);
    }
    if (argc > 1) {
        napi_get_value_int64(env, args[1], &offset);
    }
    if (argc > 2) {
        napi_get_value_int64(env, args[2], &size);
    }
    std::string err;
    std::shared_ptr<Stream> st = fd >= 0 ? OpenStreamNative(fd, offset, size, &err) : nullptr;
    if (st == nullptr && err.empty()) {
        err = "bad_fd";
    }
    int32_t handle = 0;
    int32_t rate = 0;
    int32_t channels = 0;
    int32_t fmt = 1;
    double durMs = 0;
    if (st != nullptr) {
        {
            std::lock_guard<std::mutex> lk(gStreamsMu);
            handle = gNextHandle++;
            gStreams[handle] = st;
        }
        rate = st->rate;
        channels = st->channels;
        fmt = st->fmt;
        durMs = st->durationMs;
        st->worker = std::thread(StreamLoop, st);
    }
    napi_value out = nullptr;
    napi_create_object(env, &out);
    napi_value vOk = nullptr;
    napi_value vHandle = nullptr;
    napi_value vRate = nullptr;
    napi_value vCh = nullptr;
    napi_value vFmt = nullptr;
    napi_value vDur = nullptr;
    napi_value vErr = nullptr;
    napi_get_boolean(env, st != nullptr, &vOk);
    napi_create_int32(env, handle, &vHandle);
    napi_create_int32(env, rate, &vRate);
    napi_create_int32(env, channels, &vCh);
    napi_create_int32(env, fmt, &vFmt);
    napi_create_double(env, durMs, &vDur);
    napi_create_string_utf8(env, err.c_str(), err.size(), &vErr);
    napi_set_named_property(env, out, "ok", vOk);
    napi_set_named_property(env, out, "handle", vHandle);
    napi_set_named_property(env, out, "rate", vRate);
    napi_set_named_property(env, out, "channels", vCh);
    napi_set_named_property(env, out, "sampleFormat", vFmt);
    napi_set_named_property(env, out, "durationMs", vDur);
    napi_set_named_property(env, out, "error", vErr);
    return out;
}

napi_value StreamReadNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    int32_t maxBytes = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    if (argc > 1) {
        napi_get_value_int32(env, args[1], &maxBytes);
    }
    std::shared_ptr<Stream> st = FindStream(handle);
    size_t take = 0;
    void *data = nullptr;
    napi_value ab = nullptr;
    if (st != nullptr && maxBytes > 0) {
        std::lock_guard<std::mutex> lk(st->mu);
        if (!st->seeking && st->count > 0) {
            take = std::min(st->count, static_cast<size_t>(maxBytes));
            napi_create_arraybuffer(env, take, &data, &ab);
            if (data != nullptr) {
                const size_t first = std::min(take, st->cap - st->rd);
                std::memcpy(data, st->ring.data() + st->rd, first);
                if (take > first) {
                    std::memcpy(static_cast<uint8_t *>(data) + first, st->ring.data(), take - first);
                }
                st->rd = (st->rd + take) % st->cap;
                st->count -= take;
                st->cv.notify_all();
            }
        }
    }
    if (ab == nullptr) {
        napi_create_arraybuffer(env, 0, &data, &ab);
    }
    return ab;
}

napi_value StreamSeekNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    int64_t ms = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    if (argc > 1) {
        napi_get_value_int64(env, args[1], &ms);
    }
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr) {
        {
            std::lock_guard<std::mutex> lk(st->mu);
            st->count = 0;
            st->rd = 0;
            st->wr = 0;
            st->eos = false;
            st->seeking = true;
            st->decodedBytes = 0;
            st->seekReq.store(ms < 0 ? 0 : ms);
            st->cv.notify_all();
        }
        st->anchorMs.store(ms < 0 ? 0 : ms);
        st->renderedFrames.store(0);
        st->underrunBytes.store(0);
        if (st->rendererRunning.load() && st->renderer != nullptr) {
            OH_AudioRenderer_Flush(st->renderer);
        }
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value StreamInfoNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    std::shared_ptr<Stream> st = FindStream(handle);
    std::string out = "no_stream";
    if (st != nullptr) {
        std::lock_guard<std::mutex> lk(st->mu);
        char buf[320];
        const double posMs = static_cast<double>(st->anchorMs.load()) +
            static_cast<double>(st->renderedFrames.load()) * 1000.0 / (st->rate > 0 ? st->rate : 44100);
        snprintf(buf, sizeof(buf),
            "rate=%d ch=%d fmt=%d durMs=%.0f eos=%d seeking=%d queued=%zu decoded=%lld failed=%d "
            "stage=%s code=%d posMs=%.0f run=%d underrunBytes=%llu",
            st->rate, st->channels, st->fmt, st->durationMs, st->eos ? 1 : 0, st->seeking ? 1 : 0,
            st->count, static_cast<long long>(st->decodedBytes), st->failed ? 1 : 0,
            st->errStage.c_str(), st->errCode, posMs, st->rendererRunning.load(),
            static_cast<unsigned long long>(st->underrunBytes.load()));
        out = buf;
    }
    napi_value v = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &v);
    return v;
}

napi_value StreamCloseNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    std::shared_ptr<Stream> st;
    {
        std::lock_guard<std::mutex> lk(gStreamsMu);
        auto it = gStreams.find(handle);
        if (it != gStreams.end()) {
            st = it->second;
            gStreams.erase(it);
        }
    }
    if (st != nullptr) {
        CloseStreamNative(st);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value StreamPlayNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    int32_t rc = -1;
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr && st->renderer != nullptr) {
        rc = static_cast<int32_t>(OH_AudioRenderer_Start(st->renderer));
        if (rc == AUDIOSTREAM_SUCCESS) {
            st->rendererRunning.store(1);
        }
    }
    napi_value v = nullptr;
    napi_create_int32(env, rc, &v);
    return v;
}

napi_value StreamPauseNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    int32_t rc = -1;
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr && st->renderer != nullptr && st->rendererRunning.load()) {
        rc = static_cast<int32_t>(OH_AudioRenderer_Pause(st->renderer));
        if (rc == AUDIOSTREAM_SUCCESS) {
            st->rendererRunning.store(0);
        }
    }
    napi_value v = nullptr;
    napi_create_int32(env, rc, &v);
    return v;
}

napi_value StreamStopNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    int32_t rc = -1;
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr && st->renderer != nullptr && st->rendererRunning.load()) {
        rc = static_cast<int32_t>(OH_AudioRenderer_Stop(st->renderer));
        if (rc == AUDIOSTREAM_SUCCESS) {
            st->rendererRunning.store(0);
        }
    }
    napi_value v = nullptr;
    napi_create_int32(env, rc, &v);
    return v;
}

napi_value StreamSetChainNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr && argc > 1) {
        napi_typedarray_type type;
        size_t length = 0;
        void *data = nullptr;
        napi_value arraybuffer = nullptr;
        size_t byteOffset = 0;
        if (napi_get_typedarray_info(env, args[1], &type, &length, &data, &arraybuffer, &byteOffset) ==
                napi_ok && type == napi_float64_array && data != nullptr && length >= 15) {
            const double *p = static_cast<const double *>(data);
            std::lock_guard<std::mutex> lk(st->dspMu);
            st->gainL = p[0];
            st->gainR = p[1];
            st->widthMode = p[2] > 0.5 ? 1 : 0;
            st->wa = p[3];
            st->wb = p[4];
            st->xfOn = p[5] > 0.5 ? 1 : 0;
            st->loA0 = p[6];
            st->loB1 = p[7];
            st->hiA0 = p[8];
            st->hiA1 = p[9];
            st->hiB1 = p[10];
            st->tubeDrive = p[11];
            st->eqActive = p[12] > 0.5 ? 1 : 0;
            st->preamp = p[13];
            int bands = static_cast<int>(p[14]);
            if (bands < 0) {
                bands = 0;
            }
            if (bands > Stream::kMaxBands) {
                bands = Stream::kMaxBands;
            }
            if (static_cast<int>(length) >= 15 + bands * 5) {
                for (int b = 0; b < bands; b++) {
                    const double *q = p + 15 + b * 5;
                    st->b0[b] = q[0];
                    st->b1[b] = q[1];
                    st->b2[b] = q[2];
                    st->a1[b] = q[3];
                    st->a2[b] = q[4];
                    st->z0L[b] = 0.0;
                    st->z1L[b] = 0.0;
                    st->z0R[b] = 0.0;
                    st->z1R[b] = 0.0;
                }
                st->eqBands = bands;
            }
        }
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value StreamSetFadeNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    int32_t ms = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    if (argc > 1) {
        napi_get_value_int32(env, args[1], &ms);
    }
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr) {
        std::lock_guard<std::mutex> lk(st->dspMu);
        if (ms > 0) {
            st->fadeActive = 1;
            st->fadePos = 0.0;
            st->fadeTotal = static_cast<double>(ms) * (st->rate > 0 ? st->rate : 44100) / 1000.0;
        } else {
            st->fadeActive = 0;
        }
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value StreamPositionNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t handle = 0;
    if (argc > 0) {
        napi_get_value_int32(env, args[0], &handle);
    }
    double ms = 0.0;
    std::shared_ptr<Stream> st = FindStream(handle);
    if (st != nullptr) {
        const double rate = st->rate > 0 ? static_cast<double>(st->rate) : 44100.0;
        ms = static_cast<double>(st->anchorMs.load()) +
            static_cast<double>(st->renderedFrames.load()) * 1000.0 / rate;
    }
    napi_value v = nullptr;
    napi_create_double(env, ms, &v);
    return v;
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"probe", nullptr, Probe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"probeAsync", nullptr, ProbeAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"openStream", nullptr, OpenStreamNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamRead", nullptr, StreamReadNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamSeek", nullptr, StreamSeekNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamInfo", nullptr, StreamInfoNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamClose", nullptr, StreamCloseNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamPlay", nullptr, StreamPlayNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamPause", nullptr, StreamPauseNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamStop", nullptr, StreamStopNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamSetChain", nullptr, StreamSetChainNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamSetFade", nullptr, StreamSetFadeNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"streamPosition", nullptr, StreamPositionNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module audioprobeModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "audioprobe",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterAudioprobeModule(void)
{
    napi_module_register(&audioprobeModule);
}
