import { openConnection, type RunTask } from "./connection.ts";
import { saveKey } from "./save-window.ts";
import { confirmIdentity, logIn, signUp } from "./sign-in-window.ts";
import { enableTwoFactor, saveRecoveryCodes } from "./two-factor-window.ts";

const HOST = "ai.vectorlens.agenticsecretmanagement";
const RECONNECT_ALARM = "reconnect";

let connected = false;

const runTask: RunTask = (task, app, ended) => {
  switch (task.mode) {
    case "login":
      return logIn(task.url, app.askSecret, ended);
    case "confirm":
      return confirmIdentity(task.url, app.askSecret, ended);
    case "signup":
      return signUp(task.url, task.profile, app.askSecret, ended);
    case "save":
      return saveKey(task.url, task.clicks, task.prefix ?? null, app, ended);
    case "twoFactor":
      return enableTwoFactor(task.url, task.clicks, task.finishClicks, app, ended);
    case "recoveryCodes":
      return saveRecoveryCodes(task.url, task.clicks, app, ended);
  }
};

const showState = (badge: "" | "!", title: string): void => {
  void chrome.action.setBadgeText({ text: badge });
  void chrome.action.setTitle({ title });
};

const connect = (): void => {
  if (connected) return;
  connected = true;
  // An open native port keeps the service worker alive; the alarm brings it back after a crash or an update.
  void chrome.alarms.create(RECONNECT_ALARM, { periodInMinutes: 1 });
  openConnection(chrome.runtime.connectNative(HOST), chrome.runtime.getManifest().version, runTask, {
    onOpen: () => showState("", chrome.i18n.getMessage("connected")),
    onRefused: (reason) => {
      connected = false;
      showState("!", reason === "busy" ? chrome.i18n.getMessage("otherProfile") : chrome.i18n.getMessage("otherVersion"));
    },
    onLost: () => {
      connected = false;
      showState("!", chrome.i18n.getMessage("notRunning"));
    },
    onReload: () => chrome.runtime.reload(),
  });
};

chrome.runtime.onInstalled.addListener(connect);
chrome.runtime.onStartup.addListener(connect);
chrome.alarms.onAlarm.addListener(connect);
chrome.action.onClicked.addListener(connect);
connect();
