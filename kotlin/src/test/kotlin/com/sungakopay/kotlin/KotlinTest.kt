package com.sungakopay.kotlin

import com.sungakopay.SungakoPayException
import com.sungakopay.Transport
import com.sungakopay.generated.CollectionRequest
import java.util.Optional
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlinx.coroutines.runBlocking

class KotlinTest {
    private fun client(vararg replies: Pair<Int, String>): Pair<SungakoPayClient, MutableList<String>> {
        val queue = ArrayDeque(replies.toList())
        val urls = mutableListOf<String>()
        val t = Transport { _, url, _, _, _ ->
            urls += url
            val (s, b) = queue.removeFirst()
            Transport.Response(s, Optional.empty(), b.toByteArray())
        }
        return sungakoPay { apiKey = "an_sbox_k"; apiSecret = "s"; transport = t } to urls
    }

    @Test
    fun collectAndWait() = runBlocking {
        val (c, urls) = client(
            201 to """{"data":{"id":"tx1","status":"pending","amount":"5.00"}}""",
            200 to """{"data":{"id":"tx1","status":"successful","amount":"5.00"}}""",
        )
        val tx = c.collect(CollectionRequest().amount("5.00").currencyCode("ZMW").paymentRailId(3L).reference("R1"))
        assertEquals("pending", tx.status)
        assertEquals("successful", c.waitForFinal(tx.id).status)
        assertEquals(2, urls.size)
    }

    @Test
    fun findByReferenceReturnsNullWhenAbsent() = runBlocking {
        val (c, _) = client(200 to """{"data":[],"meta":{"pagination":{"page":1}}}""")
        assertNull(c.findByReference("R1"))
    }

    @Test
    fun productionKeyOnSandboxFails() {
        assertFailsWith<IllegalArgumentException> { sungakoPay { apiKey = "an_prod_k"; apiSecret = "s" } }
    }

    @Test
    fun errorsSurface() = runBlocking {
        val (c, _) = client(409 to """{"code":"DUPLICATE_TRANSACTION","message":"dup"}""")
        val e = assertFailsWith<SungakoPayException> { c.collect(CollectionRequest().amount("1.00")) }
        assertEquals(true, e.isDuplicate)
    }
}
