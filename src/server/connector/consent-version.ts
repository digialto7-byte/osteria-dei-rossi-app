/**
 * The version of the consent text (connector.consent.* in the messages) the page shows and sends with «Consenti». Postgres keeps it on the grant; the
 * invoice tools need version 2, whose text names them. Raise it, here and in Postgres, whenever the text gains a power.
 */
export const CONSENT_VERSION = 2;
