/**
 * Reads the server's multipart/x-mixed-replace live stream with fetch rather
 * than an <img>. An <img> gives no signal when the stream stalls or the
 * connection drops: it keeps the last frame on screen as if it were live.
 * Reading the parts ourselves tells Studio when each frame arrived, so it can
 * show the frame age, notice a stall, and reconnect.
 */

export type MjpegFrame = {
  jpeg: Uint8Array;
  capturedAt?: string;
};

const HEADER_END = [13, 10, 13, 10]; // \r\n\r\n
const MAX_HEADER_BYTES = 4096;

function indexOf(haystack: Uint8Array, needle: number[], from = 0) {
  outer: for (let i = from; i <= haystack.length - needle.length; i++) {
    for (let j = 0; j < needle.length; j++) {
      if (haystack[i + j] !== needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

function concat(a: Uint8Array, b: Uint8Array) {
  if (a.length === 0) return b;
  const joined = new Uint8Array(a.length + b.length);
  joined.set(a, 0);
  joined.set(b, a.length);
  return joined;
}

/**
 * Incremental parser: push network chunks in, get whole frames out. Each part
 * is "--boundary\r\nheaders\r\n\r\n<Content-Length bytes>\r\n".
 */
export class MjpegParser {
  private buffer = new Uint8Array(0);
  private readonly decoder = new TextDecoder();

  push(chunk: Uint8Array): MjpegFrame[] {
    this.buffer = concat(this.buffer, chunk);
    const frames: MjpegFrame[] = [];
    for (;;) {
      const headerEnd = indexOf(this.buffer, HEADER_END);
      if (headerEnd < 0) {
        if (this.buffer.length > MAX_HEADER_BYTES) {
          throw new Error("Сервер прислал повреждённый кадр трансляции.");
        }
        break;
      }
      const headers = this.decoder.decode(this.buffer.subarray(0, headerEnd));
      const length = Number(/content-length:\s*(\d+)/i.exec(headers)?.[1]);
      if (!Number.isFinite(length) || length <= 0) {
        throw new Error("Сервер прислал кадр трансляции без размера.");
      }
      const start = headerEnd + HEADER_END.length;
      if (this.buffer.length < start + length) break;
      frames.push({
        jpeg: this.buffer.slice(start, start + length),
        capturedAt: /x-tilecast-captured-at:\s*(\S+)/i.exec(headers)?.[1],
      });
      // Skip the frame and the CRLF that ends it.
      let next = start + length;
      while (
        next < this.buffer.length &&
        (this.buffer[next] === 13 || this.buffer[next] === 10)
      ) {
        next++;
      }
      this.buffer = this.buffer.slice(next);
    }
    return frames;
  }
}

/**
 * Streams frames until the server ends the response, the signal aborts, or
 * the network fails. Resolves "ended" or "not-found"; throws on other errors.
 */
export async function readMjpegStream(
  url: string,
  signal: AbortSignal,
  onFrame: (frame: MjpegFrame) => void,
): Promise<"ended" | "not-found"> {
  const response = await fetch(url, {
    credentials: "same-origin",
    cache: "no-store",
    signal,
  });
  if (response.status === 404) return "not-found";
  if (!response.ok || !response.body) {
    throw new Error(`Сервер ответил HTTP ${response.status}`);
  }
  const reader = response.body.getReader();
  const parser = new MjpegParser();
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return "ended";
      for (const frame of parser.push(value)) onFrame(frame);
    }
  } finally {
    reader.releaseLock();
  }
}
