import { ImageOff, Radio, RefreshCw, Video } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { liveStreamApi, type LiveStreamSession } from "../api/liveStreams";
import { readMjpegStream } from "../api/mjpegReader";
import { previewApi } from "../api/previews";
import { Button, Dialog } from "./ui";
import "./LiveStreamDialog.css";

/** Renew well inside the server's 15-second lease, even in a slowed tab. */
const LEASE_RENEWAL_MILLIS = 5_000;
/** A frame older than this is no longer "live" on the badge. */
const LIVE_FRAME_MAX_AGE_MILLIS = 5_000;
/** An open stream with no frame for this long is reopened. */
const STALL_RECONNECT_MILLIS = 15_000;
/** While no live frame arrives, ask the player for a fresh still this often. */
const FALLBACK_CAPTURE_MILLIS = 20_000;
/** After this long without any frame, explain the likely causes. */
const NO_FRAMES_HINT_MILLIS = 12_000;

type Phase = "starting" | "streaming" | "reconnecting";

/**
 * Studio's "Watch live" window. It always shows a picture: live frames while
 * the player sends them, otherwise the newest still preview, with a line that
 * says which one is on screen and how old it is. A dropped connection, an
 * expired lease or a second viewer never leaves it frozen: it rejoins the
 * screen's stream by itself.
 */
export function LiveStreamDialog({
  open,
  screenId,
  screenName,
  csrfToken,
  onClose,
  fallbackImageUrl,
  fallbackCapturedAt,
}: {
  open: boolean;
  screenId: string;
  screenName: string;
  csrfToken: string;
  onClose: () => void;
  fallbackImageUrl?: string | null;
  fallbackCapturedAt?: string | null;
}) {
  const [session, setSession] = useState<LiveStreamSession | null>(null);
  const [phase, setPhase] = useState<Phase>("starting");
  const [frameUrl, setFrameUrl] = useState<string | null>(null);
  const [frameReceivedAt, setFrameReceivedAt] = useState<number | null>(null);
  const [frameCount, setFrameCount] = useState(0);
  const [openedAt, setOpenedAt] = useState(() => Date.now());
  const [problem, setProblem] = useState<string | null>(null);
  const [now, setNow] = useState(() => Date.now());
  const [restartToken, setRestartToken] = useState(0);
  const lastFrameAtRef = useRef(0);

  useEffect(() => {
    if (!open) return;
    let disposed = false;
    let sessionId: string | null = null;
    let streamAbort: AbortController | null = null;
    let streamOpenedAt = 0;
    let currentUrl: string | null = null;
    let retryTimer: number | undefined;
    const timers: number[] = [];

    setSession(null);
    setPhase("starting");
    setFrameUrl(null);
    setFrameReceivedAt(null);
    setFrameCount(0);
    setProblem(null);
    setOpenedAt(Date.now());
    lastFrameAtRef.current = 0;

    const message = (reason: unknown, fallback: string) =>
      reason instanceof Error && reason.message ? reason.message : fallback;

    let lastCapturedAt: string | undefined;
    const showFrame = (jpeg: Uint8Array, capturedAt?: string) => {
      // A reconnect can deliver the frame already on screen; it does not
      // make the picture any fresher.
      const repeat = capturedAt !== undefined && capturedAt === lastCapturedAt;
      lastCapturedAt = capturedAt;
      if (repeat) return;
      const url = URL.createObjectURL(new Blob([jpeg], { type: "image/jpeg" }));
      const previous = currentUrl;
      currentUrl = url;
      lastFrameAtRef.current = Date.now();
      setFrameUrl(url);
      setFrameReceivedAt(lastFrameAtRef.current);
      setFrameCount((count) => count + 1);
      setProblem(null);
      setPhase("streaming");
      // The previous frame stays valid until React swaps the image.
      if (previous)
        window.setTimeout(() => URL.revokeObjectURL(previous), 1_000);
    };

    const retry = (delay: number, action: () => void) => {
      if (disposed) return;
      window.clearTimeout(retryTimer);
      retryTimer = window.setTimeout(() => {
        if (!disposed) action();
      }, delay);
    };

    const openStream = (id: string) => {
      if (disposed || sessionId !== id) return;
      streamAbort?.abort();
      const controller = new AbortController();
      streamAbort = controller;
      streamOpenedAt = Date.now();
      readMjpegStream(
        liveStreamApi.mjpegUrl(screenId, id),
        controller.signal,
        (frame) => {
          if (!disposed && sessionId === id)
            showFrame(frame.jpeg, frame.capturedAt);
        },
      )
        .then((result) => {
          if (disposed || controller.signal.aborted || sessionId !== id) return;
          if (result === "not-found") {
            join();
            return;
          }
          setPhase("reconnecting");
          retry(1_000, () => openStream(id));
        })
        .catch((reason) => {
          if (disposed || controller.signal.aborted || sessionId !== id) return;
          setPhase("reconnecting");
          setProblem(message(reason, "Соединение с сервером прервалось."));
          retry(2_000, () => openStream(id));
        });
    };

    // Joins the screen's stream; when another Studio window already watches
    // it, both share one session.
    const join = () => {
      if (disposed) return;
      sessionId = null;
      streamAbort?.abort();
      setPhase((current) =>
        current === "starting" ? current : "reconnecting",
      );
      liveStreamApi
        .start(screenId, csrfToken)
        .then((next) => {
          if (disposed) {
            void liveStreamApi
              .end(screenId, next.id, csrfToken, true)
              .catch(() => undefined);
            return;
          }
          sessionId = next.id;
          setSession(next);
          openStream(next.id);
        })
        .catch((reason) => {
          setProblem(message(reason, "Не удалось запустить трансляцию."));
          setPhase("reconnecting");
          retry(3_000, join);
        });
    };

    const renew = () => {
      const id = sessionId;
      if (disposed || !id) return;
      liveStreamApi
        .renew(screenId, id, csrfToken)
        .then((renewed) => {
          if (!disposed && sessionId === id) setSession(renewed);
        })
        .catch((reason: unknown) => {
          // The lease is gone (server restart, expiry in a background tab):
          // start or join the screen's stream again. Other failures are a
          // network blip; the next renewal tries again.
          const status = (reason as { status?: number } | null)?.status;
          if (!disposed && sessionId === id && status === 404) join();
        });
    };

    const onVisible = () => {
      if (document.visibilityState === "visible") renew();
    };

    join();
    timers.push(window.setInterval(renew, LEASE_RENEWAL_MILLIS));
    timers.push(
      window.setInterval(() => {
        setNow(Date.now());
        // A connection can stay open while nothing arrives (a proxy holding
        // the response, a half-closed socket). Reopen it.
        const quietSince = Math.max(lastFrameAtRef.current, streamOpenedAt);
        if (
          sessionId &&
          streamOpenedAt &&
          Date.now() - quietSince > STALL_RECONNECT_MILLIS
        ) {
          setPhase("reconnecting");
          openStream(sessionId);
        }
      }, 1_000),
    );
    // Keep the still preview fresh while live frames are missing, so the
    // window still shows what the screen is doing.
    const requestStill = () => {
      if (Date.now() - lastFrameAtRef.current > LIVE_FRAME_MAX_AGE_MILLIS) {
        void previewApi.renew(screenId, csrfToken, true).catch(() => undefined);
      }
    };
    timers.push(window.setInterval(requestStill, FALLBACK_CAPTURE_MILLIS));
    document.addEventListener("visibilitychange", onVisible);

    return () => {
      disposed = true;
      timers.forEach((timer) => window.clearInterval(timer));
      window.clearTimeout(retryTimer);
      document.removeEventListener("visibilitychange", onVisible);
      streamAbort?.abort();
      if (sessionId) {
        void liveStreamApi
          .end(screenId, sessionId, csrfToken, true)
          .catch(() => undefined);
      }
      if (currentUrl) {
        const url = currentUrl;
        window.setTimeout(() => URL.revokeObjectURL(url), 1_000);
      }
    };
  }, [csrfToken, open, screenId, restartToken]);

  const frameAge =
    frameReceivedAt === null ? null : Math.max(0, now - frameReceivedAt);
  const live = frameAge !== null && frameAge <= LIVE_FRAME_MAX_AGE_MILLIS;
  const showingFallback = !frameUrl && !!fallbackImageUrl;
  const waitingTooLong =
    frameCount === 0 && now - openedAt > NO_FRAMES_HINT_MILLIS;

  let status: string;
  if (live) {
    status = `Прямая трансляция · кадр ${formatAge(frameAge)} назад`;
  } else if (frameUrl && frameAge !== null) {
    status = `Кадры не поступают ${formatAge(frameAge)} · переподключение…`;
  } else if (showingFallback) {
    status = `Последний снимок экрана${fallbackCapturedAt ? ` от ${formatTime(fallbackCapturedAt)}` : ""} · ожидание трансляции…`;
  } else {
    status =
      phase === "reconnecting" ? "Переподключение…" : "Подключение к экрану…";
  }

  return (
    <Dialog
      open={open}
      title={`Трансляция · ${screenName}`}
      onClose={onClose}
      className="live-stream-dialog"
    >
      <div className="live-stream-dialog__viewer">
        {frameUrl ? (
          <img
            src={frameUrl}
            alt={`Изображение с экрана ${screenName}`}
            className={live ? undefined : "live-stream-dialog__image--stale"}
          />
        ) : showingFallback ? (
          <img
            src={fallbackImageUrl ?? undefined}
            alt={`Последний снимок экрана ${screenName}`}
            className="live-stream-dialog__image--stale"
          />
        ) : (
          <div className="live-stream-dialog__waiting" aria-live="polite">
            {waitingTooLong ? (
              <ImageOff size={30} aria-hidden="true" />
            ) : (
              <Video size={30} aria-hidden="true" />
            )}
            <strong>{status}</strong>
            <span>Ожидание первого кадра.</span>
          </div>
        )}
        {(frameUrl || showingFallback) && (
          <span
            className={`live-stream-dialog__live${live ? "" : " live-stream-dialog__live--waiting"}`}
          >
            {live ? (
              <Radio size={13} aria-hidden="true" />
            ) : (
              <RefreshCw size={13} aria-hidden="true" />
            )}
            {live ? "В эфире" : frameUrl ? "Пауза" : "Снимок"}
          </span>
        )}
      </div>
      <div className="live-stream-dialog__details" aria-live="polite">
        <p>
          <strong>{status}</strong>
        </p>
        {problem && !live && <p>{problem}</p>}
        {waitingTooLong && (
          <p>
            Экран пока не прислал ни одного кадра. Проверьте, что экран в сети и
            плеер обновлён: LG и Samsung — открыть приложение заново (или
            переустановить IPK), Android — плеер 0.38 и новее. Пока кадров нет,
            показывается последний снимок экрана — он обновляется каждые 20
            секунд.
          </p>
        )}
        <p>
          До {session ? Math.round(1_000 / session.frameIntervalMillis) : 8}{" "}
          кадров в секунду, {session?.maxWidth ?? 640}×
          {session?.maxHeight ?? 360}.
          {session?.viewers && session.viewers > 1
            ? ` Сейчас смотрят: ${session.viewers}.`
            : ""}{" "}
          Кадры передаются, только пока открыто это окно, и нигде не
          сохраняются.
        </p>
      </div>
      <footer className="dialog-actions">
        <Button
          variant="quiet"
          onClick={() => setRestartToken((value) => value + 1)}
        >
          <RefreshCw size={15} aria-hidden="true" />
          Переподключить
        </Button>
        <Button onClick={onClose}>Закрыть</Button>
      </footer>
    </Dialog>
  );
}

function formatAge(millis: number | null) {
  if (millis === null) return "";
  if (millis < 1_000) return "меньше секунды";
  const seconds = Math.round(millis / 1_000);
  if (seconds < 60) return `${seconds} с`;
  const minutes = Math.floor(seconds / 60);
  return `${minutes} мин ${seconds % 60} с`;
}

function formatTime(value: string) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? value
    : date.toLocaleTimeString("ru-RU", {
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit",
      });
}
