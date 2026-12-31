// Stops a process group with SIGTERM, then SIGKILL if members remain after the grace period.

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => setTimeout(resolve, ms));

const groupAlive = (group: number): boolean => {
  try {
    process.kill(-group, 0);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === "EPERM";
  }
};

const signalGroup = (group: number, signal: NodeJS.Signals): void => {
  try {
    process.kill(-group, signal);
  } catch {
    // The group already exited.
  }
};

// Runners may need a moment to stop their own child process groups.
export const terminateGroup = async (group: number, graceMs: number): Promise<void> => {
  signalGroup(group, "SIGTERM");
  const deadline = Date.now() + graceMs;
  while (groupAlive(group) && Date.now() < deadline) await sleep(50);
  if (groupAlive(group)) signalGroup(group, "SIGKILL");
};
