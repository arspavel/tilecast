import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef, useState } from "react";
import {
  api,
  ApiError,
  type SystemUpdateRun,
  type SystemUpdateStatus,
} from "../api/client";
import { useAuth } from "../auth/AuthProvider";
import "./SystemUpdateSection.css";

const statusKey = ["system-update"];

const refusals: Record<string, string> = {
  update_not_package:
    "Это не файл обновления LSR signage. Нужен файл с расширением .lsrupdate, а не архив комплекта .tar.gz.",
  update_signature_invalid:
    "Подпись файла не прошла проверку: он выпущен не разработчиком этой системы или изменён.",
  update_corrupt:
    "Файл повреждён или загружен не полностью. Загрузите его ещё раз.",
  update_older:
    "Это обновление старше установленной версии. Возврат на старую версию из Studio не выполняется.",
  update_busy: "Другое обновление уже загружается или устанавливается.",
  update_no_space: "На сервере не хватает места для файла обновления.",
  update_too_large: "Файл больше допустимого размера.",
  update_unavailable: "Обновление из Studio на этом сервере не настроено.",
  update_not_uploaded: "Файл обновления не загружен.",
  backup_job_active:
    "Сейчас выполняется резервное копирование или восстановление. Дождитесь окончания.",
};

function explain(error: Error) {
  if (error instanceof ApiError) {
    if (refusals[error.code]) return refusals[error.code];
    if (error.status === 0)
      return "Связь с сервером прервалась. Проверьте сеть и загрузите файл ещё раз.";
  }
  return error.message;
}

function megabytes(bytes: number) {
  return `${Math.max(1, Math.round(bytes / 1024 / 1024))} МБ`;
}

function active(run: SystemUpdateRun | null | undefined) {
  return run?.state === "waiting" || run?.state === "running";
}

/**
 * Updating the server itself from a signed .lsrupdate file. The Owner uploads
 * the file, the server checks it, and a service on the host installs it while
 * Studio waits for the server to come back.
 */
export function SystemUpdateSection() {
  const auth = useAuth();
  const client = useQueryClient();
  const csrf = auth.status?.csrfToken ?? "";
  const picker = useRef<HTMLInputElement>(null);
  const [progress, setProgress] = useState<number | null>(null);
  const query = useQuery({
    queryKey: statusKey,
    queryFn: api.systemUpdate,
    retry: false,
    // Keep asking while installing, including while the server is restarting
    // and every request fails.
    refetchInterval: (state) => (active(state.state.data?.run) ? 3_000 : false),
    refetchIntervalInBackground: true,
  });
  const refresh = () => client.invalidateQueries({ queryKey: statusKey });
  const upload = useMutation({
    mutationFn: (file: File) => api.uploadSystemUpdate(file, csrf, setProgress),
    onSettled: () => {
      setProgress(null);
      if (picker.current) picker.current.value = "";
      return refresh();
    },
  });
  const discard = useMutation({
    mutationFn: () => api.discardSystemUpdate(csrf),
    onSuccess: refresh,
  });
  const apply = useMutation({
    mutationFn: () => api.applySystemUpdate(csrf),
    onSuccess: (run) => {
      client.setQueryData<SystemUpdateStatus>(statusKey, (current) =>
        current ? { ...current, run, log: [] } : current,
      );
      return refresh();
    },
  });

  const status = query.data;
  const run = status?.run;
  const installing = active(run);
  const stored = status?.package;
  const error = upload.error ?? apply.error ?? discard.error;

  const install = () => {
    if (!stored) return;
    const question = `Установить версию ${stored.version}? Studio будет недоступна несколько минут, экраны продолжат показывать загруженный контент. Перед установкой сервер сделает резервную копию базы и медиа.`;
    if (window.confirm(question)) {
      upload.reset();
      apply.mutate();
    }
  };

  return (
    <section className="settings-subsection system-update">
      <header>
        <h3>Обновление системы</h3>
        <p>
          Загрузите файл обновления <code>.lsrupdate</code>. Сервер проверит
          подпись, сделает резервную копию и установит новую версию.
        </p>
      </header>
      {!status ? (
        query.error ? (
          <div className="notice notice--error" role="alert">
            Не удалось получить состояние обновления. {query.error.message}
          </div>
        ) : (
          <div className="table-loading">Загрузка…</div>
        )
      ) : (
        <>
          <p className="system-update__version">
            Установлена версия{" "}
            <strong>{status.currentVersion || "неизвестна"}</strong>
          </p>

          {!status.available && !installing && (
            <div className="notice" role="status">
              Обновление из Studio на этом сервере ещё не настроено.
              Администратору нужно один раз обновить сервер командой{" "}
              <code>sudo ./update.sh</code> из нового комплекта — после этого
              здесь появится загрузка файла.
            </div>
          )}

          {run && installing && (
            <div className="notice notice--info" role="status">
              <strong>
                {run.state === "waiting"
                  ? `Запуск обновления до версии ${run.toVersion}…`
                  : `Устанавливается версия ${run.toVersion}: ${run.stage}`}
              </strong>
              <p>
                {run.stalled
                  ? run.state === "waiting"
                    ? "Служба обновления на сервере не отвечает. Администратору нужно проверить: systemctl status lsr-signage-update.path"
                    : "Установка давно не сообщает о ходе. Администратору нужно проверить сервер."
                  : query.error
                    ? "Сервер перезапускается. Страница дождётся его сама."
                    : "Это занимает несколько минут. Не выключайте сервер."}
              </p>
              {run.stalled && run.state === "waiting" && (
                <button
                  type="button"
                  className="button button--secondary"
                  onClick={() => discard.mutate()}
                >
                  Отменить обновление
                </button>
              )}
            </div>
          )}

          {run?.state === "succeeded" && (
            <div className="notice notice--info" role="status">
              <strong>Установлена версия {run.toVersion}.</strong>
              <p>
                Обновите страницу, чтобы открылась новая Studio. Если часть
                экранов показывает старый плеер, перезапустите приложение на
                панели.
              </p>
              <button
                type="button"
                className="button button--secondary"
                onClick={() => window.location.reload()}
              >
                Обновить страницу
              </button>
            </div>
          )}

          {(run?.state === "failed" || run?.state === "rolled_back") && (
            <div className="notice notice--error" role="alert">
              <strong>{run.stage}</strong>
              <p>{run.message}</p>
            </div>
          )}

          {status.available && !installing && (
            <>
              <input
                ref={picker}
                type="file"
                accept=".lsrupdate"
                hidden
                data-testid="system-update-file"
                onChange={(event) => {
                  const file = event.target.files?.[0];
                  if (!file) return;
                  apply.reset();
                  discard.reset();
                  setProgress(0);
                  upload.mutate(file);
                }}
              />
              {progress !== null ? (
                <div className="system-update__progress" role="status">
                  <progress max={100} value={progress} />
                  <span>
                    {progress < 100
                      ? `Загрузка файла: ${progress} %`
                      : "Проверка подписи и содержимого…"}
                  </span>
                </div>
              ) : stored ? (
                <div className="system-update__package">
                  <strong>
                    {stored.reinstall
                      ? `Повторная установка версии ${stored.version}`
                      : `Готово к установке: версия ${stored.version}`}
                  </strong>
                  <span>
                    {megabytes(stored.sizeBytes)} · загрузил {stored.uploadedBy}
                    , {new Date(stored.uploadedAt).toLocaleString("ru-RU")}
                  </span>
                  {stored.notes.length > 0 && (
                    <ul>
                      {stored.notes.map((note) => (
                        <li key={note}>{note}</li>
                      ))}
                    </ul>
                  )}
                  <div className="system-update__actions">
                    <button
                      type="button"
                      className="button button--primary"
                      disabled={apply.isPending}
                      onClick={install}
                    >
                      Установить обновление
                    </button>
                    <button
                      type="button"
                      className="button button--secondary"
                      onClick={() => picker.current?.click()}
                    >
                      Выбрать другой файл
                    </button>
                    <button
                      type="button"
                      className="button button--secondary"
                      disabled={discard.isPending}
                      onClick={() => discard.mutate()}
                    >
                      Убрать файл
                    </button>
                  </div>
                </div>
              ) : (
                <div className="system-update__actions">
                  <button
                    type="button"
                    className="button button--primary"
                    onClick={() => picker.current?.click()}
                  >
                    Выбрать файл обновления
                  </button>
                </div>
              )}
            </>
          )}

          {error && (
            <div className="notice notice--error" role="alert">
              {explain(error)}
            </div>
          )}

          {status.log.length > 0 && (
            <details className="system-update__log">
              <summary>Журнал установки</summary>
              <pre>{status.log.join("\n")}</pre>
            </details>
          )}
        </>
      )}
    </section>
  );
}
