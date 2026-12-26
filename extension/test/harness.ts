import { after, before } from "node:test";
import { type Browser, newHome, startBrowser } from "./browser.ts";
import { type FakeApp, startFakeApp } from "./fake-app.ts";
import { type Site, startSite } from "./site.ts";

/** One browser and one app for all tests of a file. */
export const connectedBrowser = (): { app: FakeApp; browser: Browser } => {
  const shared = {} as { app: FakeApp; browser: Browser };
  const { home, socket, remove } = newHome();
  before(async () => {
    shared.app = await startFakeApp(socket);
    shared.browser = await startBrowser(home, socket);
    await shared.app.connected();
  });
  after(async () => {
    await shared.browser?.close();
    await shared.app?.quit();
    remove();
  });
  return shared;
};

/** A site for one test only, so that tests can run side by side. */
export const withSite = (use: (site: Site) => Promise<void>) => async (): Promise<void> => {
  const site = await startSite();
  try {
    await use(site);
  } finally {
    site.server.close();
    site.server.closeAllConnections();
  }
};

/** The same server under a second name, so a different origin. */
export const secondName = (site: Site): string => site.origin.replace("127.0.0.1", "localhost");
