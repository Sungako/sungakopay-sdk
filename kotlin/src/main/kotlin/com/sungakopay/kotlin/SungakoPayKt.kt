// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

/**
 * Kotlin API for SungakoPay: suspend functions over the Java SDK, so calls
 * never block a coroutine thread. Server-side only: the API secret can move
 * money, so never ship it in an Android app.
 *
 * ```kotlin
 * val sungako = sungakoPay {
 *     apiKey = System.getenv("SUNGAKOPAY_API_KEY")
 *     apiSecret = System.getenv("SUNGAKOPAY_API_SECRET")
 *     environment = Environment.SANDBOX
 * }
 * val tx = sungako.collect(CollectionRequest().amount("250.00").currencyCode("ZMW")
 *     .paymentRailId(3L).partyIdentifier("260977123456").reference("INV-12345"))
 * ```
 */
package com.sungakopay.kotlin

import com.sungakopay.Environment
import com.sungakopay.Page
import com.sungakopay.SungakoPay
import com.sungakopay.SungakoPayException
import com.sungakopay.Transport
import com.sungakopay.generated.CollectionRequest
import com.sungakopay.generated.DisburseOrCollectRequest
import com.sungakopay.generated.PaymentRail
import com.sungakopay.generated.RefundRequest
import com.sungakopay.generated.RefundSummary
import com.sungakopay.generated.TransactionResponse
import java.time.Duration
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** Options for [sungakoPay]. */
class SungakoPayOptions {
    var apiKey: String = ""
    var apiSecret: String = ""
    var environment: Environment = Environment.SANDBOX
    var baseUrl: String? = null
    /** Retries for GET requests only. Payment POSTs are never retried. */
    var maxRetries: Int = 2
    var timeout: Duration = Duration.ofSeconds(30)
    var appInfo: String? = null
    var transport: Transport? = null
    /** Where blocking HTTP calls run. */
    var dispatcher: CoroutineDispatcher = Dispatchers.IO
}

/** Builds a [SungakoPayClient]. */
fun sungakoPay(configure: SungakoPayOptions.() -> Unit): SungakoPayClient {
    val o = SungakoPayOptions().apply(configure)
    val b = SungakoPay.builder().apiKey(o.apiKey).apiSecret(o.apiSecret).environment(o.environment)
        .maxRetries(o.maxRetries).timeout(o.timeout)
    o.baseUrl?.let { b.baseUrl(it) }
    o.appInfo?.let { b.appInfo("sungakopay-kotlin $it") } ?: b.appInfo("sungakopay-kotlin")
    o.transport?.let { b.transport(it) }
    return SungakoPayClient(b.build(), o.dispatcher)
}

/** Coroutine client. [java] is the underlying Java client for anything not wrapped here. */
class SungakoPayClient(val java: SungakoPay, private val dispatcher: CoroutineDispatcher = Dispatchers.IO) {
    private suspend fun <T> io(block: () -> T): T = withContext(dispatcher) { block() }

    /** Requests a payment from a customer. Never retried automatically. */
    suspend fun collect(request: CollectionRequest): TransactionResponse = io { java.transactions().collect(request) }

    /** Sends money from your merchant balance. Never retried automatically. */
    suspend fun disburse(request: DisburseOrCollectRequest): TransactionResponse = io { java.transactions().disburse(request) }

    /** Refunds all (omit amount) or part of a successful collection. */
    suspend fun refund(request: RefundRequest): TransactionResponse = io { java.transactions().refund(request) }

    suspend fun refundSummary(sourceTransactionId: String): RefundSummary =
        io { java.transactions().refundSummary(sourceTransactionId) }

    /** Current, authoritative state of a transaction. */
    suspend fun transaction(id: String): TransactionResponse = io { java.transactions().get(id) }

    suspend fun transactions(
        page: Int? = null, limit: Int? = null, sortBy: String? = null, order: String? = null, reference: String? = null,
    ): Page<TransactionResponse> = io {
        java.transactions().list(mapOf("page" to page, "limit" to limit, "sortBy" to sortBy, "order" to order, "reference" to reference))
    }

    /**
     * The transaction created with [reference], or null if none exists. Use it
     * after an ambiguous outcome instead of sending a new payment.
     */
    suspend fun findByReference(reference: String): TransactionResponse? =
        io { java.transactions().findByReference(reference).orElse(null) }

    suspend fun paymentRails(category: String? = null): List<PaymentRail> = io { java.paymentRails().list(category) }

    /**
     * Polls until the transaction is successful or failed. Suspends between
     * polls instead of blocking a thread. Throws [SungakoPayException.NotFinal]
     * when [timeout] runs out: the payment is still in progress, not failed.
     */
    suspend fun waitForFinal(id: String, timeout: Duration = Duration.ofMinutes(10)): TransactionResponse {
        val deadline = System.nanoTime() + timeout.toNanos()
        var interval = 2000L
        var last: TransactionResponse? = null
        while (true) {
            try {
                val t = transaction(id)
                last = t
                if (t.status == "successful" || t.status == "failed") return t
            } catch (e: SungakoPayException) {
                if (!e.isRetryable) throw e
            }
            val remaining = (deadline - System.nanoTime()) / 1_000_000
            if (remaining <= 0) throw SungakoPayException.NotFinal(last)
            delay(minOf(interval, remaining))
            interval = minOf(interval * 2, 30_000)
        }
    }
}
