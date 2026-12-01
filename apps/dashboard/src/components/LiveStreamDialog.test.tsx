// @vitest-environment jsdom

import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { LiveStreamDialog } from "./LiveStreamDialog";

const session = {
  id: "session-1",
  screenId: "screen-1",
  active: true,
  expiresAt: "2026-07-30T12:00:15Z",
  frameIntervalMillis: 125,
  maxWidth: 640,
  maxHeight: 360,
  maxFrameBytes: 102400,
};

function mjpegResponse(frames: number[][]) {
  const encoder = new TextEncoder();
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const jpeg of frames) {
        controller.enqueue(
          encoder.encode(
            `--tilecastframe\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpeg.length}\r\n\r\n`,
          ),
        );
        controller.enqueue(new Uint8Array([...jpeg, 13, 10]));
      }
      // The stream stays open like a real live stream.
    },
  });
  return new Response(body, {
    status: 200,
    headers: { "Content-Type": "multipart/x-mixed-replace" },
  });
}

function mockServer(frames: number[][]) {
  return vi.spyOn(globalThis, "fetch").mockImplementation((input, init) => {
    const url =
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.href
          : input.url;
    if (url.endsWith("/mjpeg")) return Promise.resolve(mjpegResponse(frames));
    if (init?.method === "POST" && url.endsWith("/live-stream")) {
      return Promise.resolve(
        new Response(JSON.stringify({ data: session }), { status: 201 }),
      );
    }
    return Promise.resolve(new Response(null, { status: 204 }));
  });
}

beforeEach(() => {
  HTMLDialogElement.prototype.showModal = function showModal() {
    this.open = true;
  };
  HTMLDialogElement.prototype.close = function close() {
    this.open = false;
  };
  URL.createObjectURL = vi.fn(() => "blob:frame");
  URL.revokeObjectURL = vi.fn();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("LiveStreamDialog", () => {
  it("shows streamed frames and ends the session on close", async () => {
    const fetchMock = mockServer([[0xff, 0xd8, 1, 0xff, 0xd9]]);
    const onClose = vi.fn();
    const view = render(
      <LiveStreamDialog
        open
        screenId="screen-1"
        screenName="Lobby"
        csrfToken="csrf"
        onClose={onClose}
      />,
    );

    const image = await screen.findByAltText("Изображение с экрана Lobby");
    expect(image.getAttribute("src")).toBe("blob:frame");
    expect(screen.getByText("В эфире")).toBeTruthy();
    expect(screen.getByText(/нигде не\s+сохраняются/)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Закрыть" }));
    expect(onClose).toHaveBeenCalledOnce();
    view.rerender(
      <LiveStreamDialog
        open={false}
        screenId="screen-1"
        screenName="Lobby"
        csrfToken="csrf"
        onClose={onClose}
      />,
    );
    await waitFor(() =>
      expect(
        fetchMock.mock.calls.some(
          ([, init]) => init?.method === "DELETE" && init.keepalive === true,
        ),
      ).toBe(true),
    );
  });

  it("shows the latest still while the player sends no live frames", async () => {
    mockServer([]);
    render(
      <LiveStreamDialog
        open
        screenId="screen-1"
        screenName="Lobby"
        csrfToken="csrf"
        onClose={() => undefined}
        fallbackImageUrl="/preview.jpg"
        fallbackCapturedAt="2026-12-01T10:00:00Z"
      />,
    );
    const image = await screen.findByAltText("Последний снимок экрана Lobby");
    expect(image.getAttribute("src")).toBe("/preview.jpg");
    expect(screen.getByText("Снимок")).toBeTruthy();
  });
});
