export const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

export const until = async <T>(probe: () => T | Promise<T>, what: string, patienceMs = 30_000): Promise<NonNullable<T>> => {
  const deadline = Date.now() + patienceMs;
  while (Date.now() < deadline) {
    const value = await probe();
    if (value) return value;
    await sleep(50);
  }
  throw new Error(`Waited in vain for ${what}`);
};
