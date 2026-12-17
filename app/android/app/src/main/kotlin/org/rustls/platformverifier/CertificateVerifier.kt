package org.rustls.platformverifier

import android.content.Context
import android.net.http.X509TrustManagerExtensions
import java.io.ByteArrayInputStream
import java.security.KeyStore
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import java.security.cert.CertificateExpiredException
import java.security.cert.CertificateFactory
import java.security.cert.CertificateNotYetValidException
import java.security.cert.X509Certificate
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/**
 * JNI-compatible verification result consumed by `rustls-platform-verifier` 0.7.x.
 * Field names (`code`, `message`) and status codes (0..6) must match `src/verification/android.rs`.
 */
class VerificationResult(
    @JvmField val code: Int,
    @JvmField val message: String? = null,
)

/**
 * Lightweight Android platform TLS certificate verifier backing `rustls-platform-verifier`
 * using Android's built-in `X509TrustManagerExtensions` (API 17+, zero external Maven deps).
 */
object CertificateVerifier {
    private const val STATUS_OK = 0
    private const val STATUS_UNAVAILABLE = 1
    private const val STATUS_EXPIRED = 2
    private const val STATUS_UNKNOWN_CERT = 3
    private const val STATUS_REVOKED = 4
    private const val STATUS_INVALID_ENCODING = 5
    private const val STATUS_INVALID_EXTENSION = 6

    @Volatile
    private var cachedExtensions: X509TrustManagerExtensions? = null

    private fun getTrustManagerExtensions(): X509TrustManagerExtensions? {
        cachedExtensions?.let { return it }
        return synchronized(this) {
            cachedExtensions?.let { return it }
            val factory = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            factory.init(null as KeyStore?)
            val tm = factory.trustManagers.filterIsInstance<X509TrustManager>().firstOrNull()
                ?: return null
            val ext = X509TrustManagerExtensions(tm)
            cachedExtensions = ext
            ext
        }
    }

    @JvmStatic
    fun verifyCertificateChain(
        context: Context,
        serverName: String,
        authType: String,
        allowedEkus: Array<String>,
        ocspResponse: ByteArray?,
        now: Long,
        certChain: Array<ByteArray>,
    ): VerificationResult {
        if (certChain.isEmpty()) {
            return VerificationResult(STATUS_INVALID_ENCODING, "Empty certificate chain")
        }

        val certs: Array<X509Certificate> = try {
            val cf = CertificateFactory.getInstance("X.509")
            Array(certChain.size) { i ->
                cf.generateCertificate(ByteArrayInputStream(certChain[i])) as X509Certificate
            }
        } catch (e: Exception) {
            return VerificationResult(
                STATUS_INVALID_ENCODING,
                e.message ?: "Failed to decode X.509 certificate",
            )
        }

        // Validate Extended Key Usage (if present on leaf certificate)
        try {
            val leafEkus = certs[0].extendedKeyUsage
            if (leafEkus != null && allowedEkus.isNotEmpty() && leafEkus.none { allowedEkus.contains(it) }) {
                return VerificationResult(
                    STATUS_INVALID_EXTENSION,
                    "Certificate does not include any required EKU",
                )
            }
        } catch (e: Exception) {
            return VerificationResult(
                STATUS_INVALID_EXTENSION,
                e.message ?: "Invalid EKU extension",
            )
        }

        val extensions = try {
            getTrustManagerExtensions()
        } catch (e: Exception) {
            return VerificationResult(
                STATUS_UNAVAILABLE,
                e.message ?: "Failed to initialize system TrustManager",
            )
        } ?: return VerificationResult(STATUS_UNAVAILABLE, "No system X509TrustManager available")

        return try {
            extensions.checkServerTrusted(certs, authType, serverName)
            VerificationResult(STATUS_OK, null)
        } catch (e: Exception) {
            classifyVerificationError(e)
        }
    }

    private fun classifyVerificationError(err: Throwable): VerificationResult {
        var cur: Throwable? = err
        while (cur != null) {
            when (cur) {
                is CertificateExpiredException, is CertificateNotYetValidException -> {
                    return VerificationResult(STATUS_EXPIRED, cur.message ?: "Certificate expired")
                }
                is CertPathValidatorException -> {
                    val reason = cur.reason
                    if (reason == CertPathValidatorException.BasicReason.REVOKED) {
                        return VerificationResult(STATUS_REVOKED, cur.message ?: "Certificate revoked")
                    }
                    if (reason == CertPathValidatorException.BasicReason.EXPIRED ||
                        reason == CertPathValidatorException.BasicReason.NOT_YET_VALID
                    ) {
                        return VerificationResult(STATUS_EXPIRED, cur.message ?: "Certificate expired")
                    }
                }
            }
            cur = cur.cause
        }
        return VerificationResult(
            STATUS_UNKNOWN_CERT,
            err.message ?: (err as? CertificateException)?.toString() ?: "Certificate not trusted",
        )
    }
}
