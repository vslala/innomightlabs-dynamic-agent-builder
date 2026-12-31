import type { DrivePickerSession } from "../../../types/connectors";

const GOOGLE_API_SCRIPT = "https://apis.google.com/js/api.js";
const PICKER_FAILED = "Google's file picker didn't load. Check your connection or ad blocker, then try again.";

interface DocsView {
  setIncludeFolders(include: boolean): DocsView;
  setEnableDrives(enable: boolean): DocsView;
}

interface PickerBuilder {
  setAppId(appId: string): PickerBuilder;
  setDeveloperKey(key: string): PickerBuilder;
  setOAuthToken(token: string): PickerBuilder;
  addView(view: DocsView): PickerBuilder;
  enableFeature(feature: string): PickerBuilder;
  setCallback(callback: (data: { action: string; docs?: unknown[] }) => void): PickerBuilder;
  build(): { setVisible(visible: boolean): void; dispose(): void };
}

/** The part of `google.picker` this page uses. */
export interface PickerApi {
  DocsView: new () => DocsView;
  PickerBuilder: new () => PickerBuilder;
  Action: { PICKED: string; CANCEL: string };
  Feature: { MULTISELECT_ENABLED: string; SUPPORT_DRIVES: string };
}

interface GoogleWindow {
  gapi?: { load(library: string, options: { callback: () => void; onerror: () => void }): void };
  google?: { picker?: PickerApi };
}

let loading: Promise<PickerApi> | null = null;

/** Google's script is fetched the first time someone chooses files, never on page load. */
function loadPickerApi(): Promise<PickerApi> {
  loading ??= new Promise<PickerApi>((resolve, reject) => {
    const google = window as unknown as GoogleWindow;
    const fail = () => reject(new Error(PICKER_FAILED));
    const script = document.createElement("script");
    script.src = GOOGLE_API_SCRIPT;
    script.async = true;
    script.onload = () =>
      google.gapi?.load("picker", {
        callback: () => (google.google?.picker ? resolve(google.google.picker) : fail()),
        onerror: fail,
      });
    script.onerror = () => {
      script.remove();
      fail();
    };
    document.head.appendChild(script);
  }).catch((error: unknown) => {
    loading = null;
    throw error;
  });
  return loading;
}

/**
 * Google's own file chooser. Choosing a file is what gives InnoMight access to it, so there is nothing to send back:
 * this resolves with how many were chosen, 0 when the person closed it.
 */
export async function chooseDriveFiles(
  session: DrivePickerSession,
  load: () => Promise<PickerApi> = loadPickerApi
): Promise<number> {
  const api = await load();
  const files = () => new api.DocsView().setIncludeFolders(true);
  return new Promise((resolve) => {
    const picker = new api.PickerBuilder()
      .setAppId(session.app_id)
      .setDeveloperKey(session.api_key)
      .setOAuthToken(session.access_token)
      .addView(files())
      .addView(files().setEnableDrives(true))
      .enableFeature(api.Feature.MULTISELECT_ENABLED)
      .enableFeature(api.Feature.SUPPORT_DRIVES)
      .setCallback((data) => {
        if (data.action !== api.Action.PICKED && data.action !== api.Action.CANCEL) return;
        picker.dispose();
        resolve(data.action === api.Action.PICKED ? (data.docs?.length ?? 0) : 0);
      })
      .build();
    picker.setVisible(true);
  });
}
