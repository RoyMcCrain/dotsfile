const MIN_REMAINING_PERCENT = 30;
const MAX_SECONDS_LEFT = 48 * 60 * 60;

// Quota left at reset is lost, so a large balance close to reset is used first.
// resetsAt is Unix seconds; now is milliseconds.
export const isExpiringSoon = (
  weekly: { remainingPercent: number; resetsAt?: number } | undefined,
  now: number,
) => {
  if (weekly?.resetsAt === undefined) return false;
  const secondsLeft = weekly.resetsAt - now / 1000;
  return weekly.remainingPercent >= MIN_REMAINING_PERCENT &&
    secondsLeft > 0 && secondsLeft <= MAX_SECONDS_LEFT;
};
