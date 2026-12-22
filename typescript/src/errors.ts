// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

/**
 * A request SungakoPay rejected. `code` is stable and machine-readable (for
 * example INVALID_REQUEST or DUPLICATE_TRANSACTION); quote `traceId` to
 * support.
 */
export class SungakoPayError extends Error {
  readonly status: number;
  readonly code: string;
  readonly traceId?: string;
  readonly data?: unknown;

  constructor(status: number, code: string, message: string, traceId?: string, data?: unknown) {
    super(traceId ? `${status} ${code}: ${message} (trace ${traceId})` : `${status} ${code}: ${message}`);
    this.name = "SungakoPayError";
    this.status = status;
    this.code = code;
    this.traceId = traceId;
    this.data = data;
  }

  /** The reference was already used: the original payment exists, do not create another. */
  get isDuplicate(): boolean {
    return this.code === "DUPLICATE_TRANSACTION";
  }

  /** Credentials or signature rejected: check key, secret, environment and clock. */
  get isAuthentication(): boolean {
    return this.status === 401;
  }
}

/** The webhook signature or timestamp did not verify. Respond 400. */
export class WebhookVerificationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "WebhookVerificationError";
  }
}

/**
 * `waitForFinal` ran out of time or was aborted. The payment is still in
 * progress, not failed: keep tracking it by webhook or later polling.
 */
export class TransactionNotFinalError extends Error {
  constructor(readonly lastTransaction?: { id: string; status: string }) {
    super(`SungakoPay: transaction${lastTransaction ? ` ${lastTransaction.id} is still ${lastTransaction.status}` : " is not final yet"}.`);
    this.name = "TransactionNotFinalError";
  }
}
