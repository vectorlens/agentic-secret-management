/** Requests without an answer yet. Each gets exactly one: the real one, or `late` after its deadline. */
export const createWaiting = <Answer>() => {
  const waiting = new Map<string, (answer: Answer) => void>();

  const settle = (requestId: string, answer: Answer): void => {
    const resolve = waiting.get(requestId);
    waiting.delete(requestId);
    resolve?.(answer);
  };

  return {
    settle,
    wait: (requestId: string, deadlineMs: number, late: Answer): Promise<Answer> =>
      new Promise((resolve) => {
        const timer = setTimeout(() => settle(requestId, late), deadlineMs);
        waiting.set(requestId, (answer) => {
          clearTimeout(timer);
          resolve(answer);
        });
      }),
    settleAll: (answer: Answer): void => {
      for (const requestId of [...waiting.keys()]) settle(requestId, answer);
    },
  };
};
