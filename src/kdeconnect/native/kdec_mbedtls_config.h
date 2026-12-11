/*
 * KDE Connect (lib/kdec.so): the apps' mbedTLS configuration plus what a
 * KDE Connect device needs on top of a TLS client:
 *  - a TLS server: the side that opened the TCP connection (and the side
 *    that offers a file) acts as the TLS server in KDE Connect;
 *  - writing a key and a self-signed certificate (CN = device id, O = KDE,
 *    OU = KDE Connect), made once on the reader.
 * Only lib/kdec.so is built with it (the other apps keep their size).
 */
#ifndef KDEC_MBEDTLS_CONFIG_H
#define KDEC_MBEDTLS_CONFIG_H

#include "../../browser/native/mbedtls_config.h"

#define MBEDTLS_SSL_SRV_C
#define MBEDTLS_X509_CREATE_C
#define MBEDTLS_X509_CRT_WRITE_C
#define MBEDTLS_PK_WRITE_C
#define MBEDTLS_PEM_WRITE_C

#endif
