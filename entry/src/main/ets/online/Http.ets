import { http } from '@kit.NetworkKit';

export interface HttpReply {
  code: number;
  text: string;
  bytes: ArrayBuffer;
  headers: string;
}

class RequestOptions implements http.HttpRequestOptions {
  method?: http.RequestMethod;
  header?: Object;
  connectTimeout?: number;
  readTimeout?: number;
  expectDataType?: http.HttpDataType;
  usingCache?: boolean;
  body?: string | Object | ArrayBuffer;
}

/** Small HTTPS client shared by lyrics, scrobbling, and artist image sources. */
export class OnlineHttp {
  private readonly agent: string;

  constructor(agent: string = 'FunePlayer-HarmonyOS/1.0') {
    this.agent = agent;
  }

  async request(url: string, method: http.RequestMethod = http.RequestMethod.GET,
    headers: Map<string, string> = new Map<string, string>(), body: string | ArrayBuffer | Object | null = null,
    binary: boolean = false): Promise<HttpReply> {
    const req = http.createHttp();
    try {
      const h = new Map<string, string>();
      h.set('User-Agent', this.agent);
      headers.forEach((value: string, key: string): void => { h.set(key, value); });
      const opts = new RequestOptions();
      opts.method = method;
      opts.header = this.headerObject(h);
      opts.connectTimeout = 12000;
      opts.readTimeout = 18000;
      opts.expectDataType = binary ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING;
      opts.usingCache = false;
      if (body !== null) {
        opts.body = body;
      }
      const r: http.HttpResponse = await req.request(url, opts);
      let text = '';
      let bytes = new ArrayBuffer(0);
      if (typeof r.result === 'string') {
        text = r.result;
      } else if (r.result instanceof ArrayBuffer) {
        bytes = r.result;
      } else {
        text = JSON.stringify(r.result);
      }
      const responseHeaders: string = JSON.stringify(r.header);
      return { code: Number(r.responseCode), text, bytes, headers: responseHeaders };
    } finally {
      req.destroy();
    }
  }

  get(url: string, headers: Map<string, string> = new Map<string, string>()): Promise<HttpReply> {
    return this.request(url, http.RequestMethod.GET, headers);
  }

  postJson(url: string, body: Object, headers: Map<string, string> = new Map<string, string>()): Promise<HttpReply> {
    const h = new Map<string, string>();
    h.set('Content-Type', 'application/json');
    headers.forEach((value: string, key: string): void => { h.set(key, value); });
    return this.request(url, http.RequestMethod.POST, h, body);
  }

  postForm(url: string, fields: Map<string, string>, headers: Map<string, string> = new Map<string, string>()): Promise<HttpReply> {
    const pairs: string[] = [];
    fields.forEach((v: string, k: string): void => {
      pairs.push(`${encodeURIComponent(k)}=${encodeURIComponent(v).replace(/%20/g, '+')}`);
    });
    const h = new Map<string, string>();
    h.set('Content-Type', 'application/x-www-form-urlencoded');
    headers.forEach((value: string, key: string): void => { h.set(key, value); });
    return this.request(url, http.RequestMethod.POST, h, pairs.join('&'));
  }

  getBytes(url: string, headers: Map<string, string> = new Map<string, string>()): Promise<HttpReply> {
    return this.request(url, http.RequestMethod.GET, headers, null, true);
  }

  private headerObject(headers: Map<string, string>): Object {
    const fields: string[] = [];
    headers.forEach((value: string, key: string): void => {
      fields.push(`${JSON.stringify(key)}:${JSON.stringify(value)}`);
    });
    return JSON.parse(`{${fields.join(',')}}`) as Object;
  }
}
