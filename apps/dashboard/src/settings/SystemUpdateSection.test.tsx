// @vitest-environment jsdom

import { cleanup, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { SystemUpdateStatus } from "../api/client";
import { SystemUpdateSection } from "./SystemUpdateSection";

vi.mock("../auth/AuthProvider", () => ({
  useAuth: () => ({ status: { csrfToken: "token" } }),
}));

const empty: SystemUpdateStatus = {
  available: true,
  currentVersion: "1.1.0",
  package: null,
  run: null,
  log: [],
};

const uploaded: SystemUpdateStatus = {
  ...empty,
  package: {
    version: "1.2.0",
    sizeBytes: 290 * 1024 * 1024,
    notes: ["Исправлен показ картинок"],
    createdAt: "2026-12-07T10:00:00Z",
    uploadedAt: "2026-12-07T11:00:00Z",
    uploadedBy: "Анна",
    reinstall: false,
  },
};

function renderSection(status: SystemUpdateStatus) {
  const fetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) =>
    Promise.resolve(
      new Response(
        JSON.stringify({
          data:
            init?.method === "POST"
              ? {
                  id: "1",
                  state: "waiting",
                  toVersion: "1.2.0",
                  stalled: false,
                }
              : status,
        }),
        { status: init?.method === "POST" ? 202 : 200 },
      ),
    ),
  );
  vi.stubGlobal("fetch", fetch);
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  render(
    <QueryClientProvider client={client}>
      <SystemUpdateSection />
    </QueryClientProvider>,
  );
  return fetch;
}

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("SystemUpdateSection", () => {
  it("explains how to enable updates on a server without the service", async () => {
    renderSection({ ...empty, available: false });
    expect(await screen.findByText(/ещё не настроено/)).toBeTruthy();
    expect(screen.queryByText("Выбрать файл обновления")).toBeNull();
  });

  it("installs the uploaded version only after confirmation", async () => {
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false);
    const fetch = renderSection(uploaded);
    const button = await screen.findByText("Установить обновление");
    expect(screen.getByText("Исправлен показ картинок")).toBeTruthy();
    const posted = () =>
      fetch.mock.calls.filter(([, init]) => init?.method === "POST");

    await userEvent.click(button);
    expect(posted()).toHaveLength(0);

    confirm.mockReturnValue(true);
    await userEvent.click(button);
    await waitFor(() => expect(posted()).toHaveLength(1));
    expect(posted()[0]![0]).toBe("/api/v1/system/update/apply");
  });

  it("shows the stage while installing and hides the file picker", async () => {
    renderSection({
      ...empty,
      run: {
        id: "1",
        state: "running",
        stage: "Резервная копия базы и медиа",
        message: "",
        fromVersion: "1.1.0",
        toVersion: "1.2.0",
        startedAt: "",
        updatedAt: "",
        finishedAt: "",
        stalled: false,
      },
      log: ["==> Резервная копия базы и медиа"],
    });
    expect(
      await screen.findByText(/Устанавливается версия 1\.2\.0/),
    ).toBeTruthy();
    expect(screen.queryByText("Выбрать файл обновления")).toBeNull();
    expect(screen.getByText("Журнал установки")).toBeTruthy();
  });

  it("reports a rollback with its reason", async () => {
    renderSection({
      ...empty,
      run: {
        id: "1",
        state: "rolled_back",
        stage: "Выполнен возврат на версию 1.1.0",
        message: "Новая версия не запустилась",
        fromVersion: "1.1.0",
        toVersion: "1.2.0",
        startedAt: "",
        updatedAt: "",
        finishedAt: "",
        stalled: false,
      },
    });
    expect((await screen.findByRole("alert")).textContent).toContain(
      "Новая версия не запустилась",
    );
    expect(screen.getByText("Выбрать файл обновления")).toBeTruthy();
  });
});
