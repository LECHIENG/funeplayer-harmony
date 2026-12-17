cmake_minimum_required(VERSION 3.5.0)
project(audioprobe)

add_library(audioprobe SHARED audioprobe.cpp)

target_link_libraries(audioprobe PUBLIC
    libace_napi.z.so
    libnative_media_core.so
    libnative_media_avsource.so
    libnative_media_avdemuxer.so
    libnative_media_acodec.so
    libnative_media_codecbase.so
    libohaudio.so
)
