import { useMutation } from "@tanstack/react-query";
import { EyeOff, Info } from "lucide-react";
import { useState } from "react";
import { api } from "../api/client";
import { useAuth } from "../auth/AuthProvider";

const durations = [
  { seconds: 30, label: "30 секунд" },
  { seconds: 120, label: "2 минуты" },
  { seconds: 600, label: "10 минут" },
  { seconds: 3600, label: "1 час" },
];

/**
 * Opens the panel's own service overlay (what the remote's Up button shows)
 * from Studio, so a technician at the screen does not need a remote. The
 * panel picks the command up within about ten seconds.
 */
export function ServiceInfoOnScreen({
  screenId,
  variant = "full",
}: {
  screenId: string;
  /** "button" is the one-click header action; "full" adds duration and hide. */
  variant?: "button" | "full";
}) {
  const auth = useAuth();
  const [seconds, setSeconds] = useState(120);
  const [sent, setSent] = useState<string | null>(null);
  const send = useMutation({
    mutationFn: (durationSeconds: number) =>
      api.createScreenCommand(
        screenId,
        "show_service_info",
        { durationSeconds },
        auth.status?.csrfToken ?? "",
      ),
    onSuccess: (_, durationSeconds) => {
      const label = durations.find(
        (item) => item.seconds === durationSeconds,
      )?.label;
      setSent(
        durationSeconds > 0
          ? `Отправлено: сведения появятся на экране в течение 10 секунд${label ? ` и будут видны ${label}` : ""}.`
          : "Отправлено: сведения скроются с экрана в течение 10 секунд.",
      );
    },
    onError: () => setSent(null),
  });

  if (variant === "button") {
    return (
      <button
        type="button"
        className="button button--secondary"
        disabled={send.isPending}
        aria-label="Сведения на экране"
        title={
          send.error instanceof Error
            ? `Команда не отправлена: ${send.error.message}`
            : "Показать служебную информацию на самом экране на 2 минуты — как по кнопке «Вверх» на пульте"
        }
        onClick={() => send.mutate(120)}
      >
        <Info size={15} aria-hidden="true" />
        {send.isError
          ? "Не отправлено — повторить"
          : send.isSuccess
            ? "Отправлено на экран"
            : "Сведения на экране"}
      </button>
    );
  }

  return (
    <div className="service-info-on-screen">
      <div className="service-info-on-screen__controls">
        <label>
          <span>Показать на экране на</span>
          <select
            value={seconds}
            onChange={(event) => setSeconds(Number(event.target.value))}
          >
            {durations.map((item) => (
              <option key={item.seconds} value={item.seconds}>
                {item.label}
              </option>
            ))}
          </select>
        </label>
        <button
          type="button"
          className="button button--secondary button--compact"
          disabled={send.isPending}
          onClick={() => send.mutate(seconds)}
        >
          <Info size={14} aria-hidden="true" />
          Показать
        </button>
        <button
          type="button"
          className="button button--quiet button--compact"
          disabled={send.isPending}
          onClick={() => send.mutate(0)}
        >
          <EyeOff size={14} aria-hidden="true" />
          Скрыть
        </button>
      </div>
      {send.error && (
        <p className="service-info-on-screen__status service-info-on-screen__status--error">
          {send.error instanceof Error
            ? send.error.message
            : "Команду не удалось отправить."}
        </p>
      )}
      {sent && !send.error && (
        <p className="service-info-on-screen__status">{sent}</p>
      )}
    </div>
  );
}
