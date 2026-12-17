let next = 0;

/** A fresh id for a print job (per tab). */
export function nextComandaJobId(): number {
  next += 1;
  return next;
}
