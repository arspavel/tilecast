import { describe, expect, it } from "vitest";
import { MjpegParser } from "./mjpegReader";

const encoder = new TextEncoder();

function part(bytes: number[], capturedAt = "2026-12-01T10:00:00Z") {
  const header = encoder.encode(
    `--tilecastframe\r\nContent-Type: image/jpeg\r\nContent-Length: ${bytes.length}\r\nX-Tilecast-Captured-At: ${capturedAt}\r\n\r\n`,
  );
  const body = new Uint8Array([...header, ...bytes, 13, 10]);
  return body;
}

describe("MjpegParser", () => {
  it("splits consecutive parts into frames", () => {
    const parser = new MjpegParser();
    const stream = new Uint8Array([
      ...part([0xff, 0xd8, 1, 0xff, 0xd9]),
      ...part([0xff, 0xd8, 2, 0xff, 0xd9], "2026-12-01T10:00:01Z"),
    ]);
    const frames = parser.push(stream);
    expect(frames).toHaveLength(2);
    expect(Array.from(frames[0]!.jpeg)).toEqual([0xff, 0xd8, 1, 0xff, 0xd9]);
    expect(frames[1]!.capturedAt).toBe("2026-12-01T10:00:01Z");
  });

  it("waits for a frame split across network chunks", () => {
    const parser = new MjpegParser();
    const whole = part([0xff, 0xd8, 9, 9, 9, 0xff, 0xd9]);
    expect(parser.push(whole.slice(0, 20))).toHaveLength(0);
    expect(parser.push(whole.slice(20, whole.length - 4))).toHaveLength(0);
    const frames = parser.push(whole.slice(whole.length - 4));
    expect(frames).toHaveLength(1);
    expect(frames[0]!.jpeg[2]).toBe(9);
  });

  it("rejects a part without a length", () => {
    const parser = new MjpegParser();
    expect(() =>
      parser.push(
        encoder.encode("--tilecastframe\r\nContent-Type: image/jpeg\r\n\r\n"),
      ),
    ).toThrow();
  });
});
