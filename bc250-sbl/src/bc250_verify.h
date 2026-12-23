/* SPDX-License-Identifier: GPL-3.0-or-later
 * The signature check of bc250-sbl.efi: is this boot file signed by a certificate in db, and not refused by dbx?
 *
 * It follows the public specifications: the PE/COFF Authenticode hash, PKCS #7 SignedData (RFC 2315), X.509 (RFC 5280),
 * PKCS #1 v1.5 (RFC 8017) and the EFI_SIGNATURE_LIST of the UEFI specification. Only what Windows' boot manager uses is
 * supported: SHA-256 and RSA of 2048 to 4096 bits. Anything else, and anything that does not parse, is refused.
 * As in UEFI Secure Boot, the validity dates of the certificates are not looked at.
 *
 * Plain C without UEFI types and without a C library, so test/verify_test.c runs it on the host. */
#ifndef BC250_VERIFY_H_
#define BC250_VERIFY_H_

typedef unsigned char bv_u8; typedef unsigned int bv_u32; typedef unsigned long long bv_u64;

enum bc250_verdict {
    BC250_VERIFY_OK = 0,
    BC250_VERIFY_BADPE,         /* not a whole PE file */
    BC250_VERIFY_UNSIGNED,      /* no signature in it that can be read */
    BC250_VERIFY_CHANGED,       /* the signature is of another file */
    BC250_VERIFY_BADSIG,        /* the signature itself is wrong */
    BC250_VERIFY_UNTRUSTED,     /* signed, but by no certificate in db */
    BC250_VERIFY_REVOKED        /* the file or a certificate is in dbx */
};
static inline const char *bc250_verify_name(int v)
{
    switch (v) {
    case BC250_VERIFY_OK: return "ok"; case BC250_VERIFY_BADPE: return "badpe"; case BC250_VERIFY_UNSIGNED: return "unsigned";
    case BC250_VERIFY_CHANGED: return "changed"; case BC250_VERIFY_BADSIG: return "badsig"; case BC250_VERIFY_UNTRUSTED: return "untrusted";
    case BC250_VERIFY_REVOKED: return "revoked";
    }
    return "unknown";
}

static inline int bv_same(const bv_u8 *a, const bv_u8 *b, bv_u32 n) { while (n--) if (*a++ != *b++) return 0; return 1; }
static inline bv_u32 bv_le(const bv_u8 *p, unsigned n) { bv_u32 v = 0; while (n--) v = (v << 8) | p[n]; return v; }

/* ---- SHA-256 (FIPS 180-4) ---- */
struct bv_sha { bv_u32 h[8]; bv_u64 len; bv_u8 b[64]; };
static inline bv_u32 bv_ror(bv_u32 x, unsigned n) { return (x >> n) | (x << (32 - n)); }
static void bv_sha_block(struct bv_sha *s, const bv_u8 *p)
{
    static const bv_u32 K[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,
        0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,
        0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,
        0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2 };
    bv_u32 w[64], v[8], a, b; unsigned i;
    for (i = 0; i < 16; i++) w[i] = ((bv_u32)p[4*i] << 24) | ((bv_u32)p[4*i+1] << 16) | ((bv_u32)p[4*i+2] << 8) | p[4*i+3];
    for (; i < 64; i++)
        w[i] = w[i-16] + w[i-7] + (bv_ror(w[i-15],7) ^ bv_ror(w[i-15],18) ^ (w[i-15] >> 3)) + (bv_ror(w[i-2],17) ^ bv_ror(w[i-2],19) ^ (w[i-2] >> 10));
    for (i = 0; i < 8; i++) v[i] = s->h[i];
    for (i = 0; i < 64; i++) {
        a = v[7] + (bv_ror(v[4],6) ^ bv_ror(v[4],11) ^ bv_ror(v[4],25)) + ((v[4] & v[5]) ^ (~v[4] & v[6])) + K[i] + w[i];
        b = (bv_ror(v[0],2) ^ bv_ror(v[0],13) ^ bv_ror(v[0],22)) + ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]));
        v[7] = v[6]; v[6] = v[5]; v[5] = v[4]; v[4] = v[3] + a; v[3] = v[2]; v[2] = v[1]; v[1] = v[0]; v[0] = a + b;
    }
    for (i = 0; i < 8; i++) s->h[i] += v[i];
}
static void bv_sha_init(struct bv_sha *s)
{
    static const bv_u32 H[8] = { 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19 };
    unsigned i; for (i = 0; i < 8; i++) s->h[i] = H[i];
    s->len = 0;
}
static void bv_sha_add(struct bv_sha *s, const bv_u8 *p, bv_u64 n)
{
    unsigned at = (unsigned)(s->len & 63); s->len += n;
    while (n) {
        if (!at && n >= 64) { bv_sha_block(s, p); p += 64; n -= 64; continue; }
        s->b[at++] = *p++; n--;
        if (at == 64) { bv_sha_block(s, s->b); at = 0; }
    }
}
static void bv_sha_end(struct bv_sha *s, bv_u8 out[32])
{
    bv_u64 bits = s->len * 8; bv_u8 c = 0x80, z = 0, l[8]; unsigned i;
    bv_sha_add(s, &c, 1); while ((s->len & 63) != 56) bv_sha_add(s, &z, 1);
    for (i = 0; i < 8; i++) l[i] = (bv_u8)(bits >> (56 - 8 * i));
    bv_sha_add(s, l, 8);
    for (i = 0; i < 32; i++) out[i] = (bv_u8)(s->h[i / 4] >> (24 - 8 * (i % 4)));
}
static void bv_sha256(const bv_u8 *p, bv_u64 n, bv_u8 out[32]) { struct bv_sha s; bv_sha_init(&s); bv_sha_add(&s, p, n); bv_sha_end(&s, out); }

/* ---- RSA, public key only: s^e mod n in Montgomery form ---- */
#define BV_LIMBS 128u                                                       /* 4096 bits */
struct bv_key { const bv_u8 *n; bv_u32 nlen; bv_u32 e; };
static int bv_ge(const bv_u32 *a, const bv_u32 *b, unsigned k) { while (k--) if (a[k] != b[k]) return a[k] > b[k]; return 1; }
static void bv_sub(bv_u32 *a, const bv_u32 *b, unsigned k)
{
    bv_u64 c = 0; unsigned i; for (i = 0; i < k; i++) { bv_u64 d = (bv_u64)a[i] - b[i] - c; a[i] = (bv_u32)d; c = (d >> 32) & 1; }
}
static void bv_mul(bv_u32 *r, const bv_u32 *a, const bv_u32 *b, const bv_u32 *n, bv_u32 inv, unsigned k)
{
    bv_u32 t[BV_LIMBS + 2]; unsigned i, j;
    for (i = 0; i < k + 2; i++) t[i] = 0;
    for (i = 0; i < k; i++) {
        bv_u64 c = 0; bv_u32 m;
        for (j = 0; j < k; j++) { c += (bv_u64)a[j] * b[i] + t[j]; t[j] = (bv_u32)c; c >>= 32; }
        c += t[k]; t[k] = (bv_u32)c; t[k + 1] = (bv_u32)(c >> 32);
        m = t[0] * inv; c = ((bv_u64)m * n[0] + t[0]) >> 32;
        for (j = 1; j < k; j++) { c += (bv_u64)m * n[j] + t[j]; t[j - 1] = (bv_u32)c; c >>= 32; }
        c += t[k]; t[k - 1] = (bv_u32)c; t[k] = t[k + 1] + (bv_u32)(c >> 32);
    }
    if (t[k] || bv_ge(t, n, k)) bv_sub(t, n, k);
    for (i = 0; i < k; i++) r[i] = t[i];
}
static void bv_load(bv_u32 *r, const bv_u8 *p, unsigned k)
{
    unsigned i; for (i = 0; i < k; i++) { const bv_u8 *q = p + 4 * (k - 1 - i); r[i] = ((bv_u32)q[0] << 24) | ((bv_u32)q[1] << 16) | ((bv_u32)q[2] << 8) | q[3]; }
}
/* 1 when sig is the PKCS #1 v1.5 signature of this SHA-256 hash. The whole block is compared, padding included. */
static int bv_rsa(const struct bv_key *key, const bv_u8 *sig, bv_u32 len, const bv_u8 hash[32])
{
    static const bv_u8 pre[19] = { 0x30,0x31,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01,0x05,0x00,0x04,0x20 };
    bv_u32 n[BV_LIMBS], s[BV_LIMBS], x[BV_LIMBS], one[BV_LIMBS], inv = 1; unsigned k = key->nlen / 4, i; int bit;
    if (key->nlen < 256 || key->nlen > 512 || key->nlen % 4 || len != key->nlen || !(key->n[0] & 0x80) || !(key->n[len - 1] & 1) || key->e < 3 || !(key->e & 1)) return 0;
    bv_load(n, key->n, k); bv_load(s, sig, k);
    if (bv_ge(s, n, k)) return 0;
    for (i = 0; i < 5; i++) inv *= 2 - n[0] * inv;
    inv = 0 - inv;
    /* s * 2^(32k) mod n, by doubling */
    for (i = 0; i < 32 * k; i++) {
        bv_u32 top = s[k - 1] >> 31; unsigned j;
        for (j = k - 1; j; j--) s[j] = (s[j] << 1) | (s[j - 1] >> 31);
        s[0] <<= 1;
        if (top || bv_ge(s, n, k)) bv_sub(s, n, k);
    }
    for (i = 0; i < k; i++) { x[i] = s[i]; one[i] = 0; }
    one[0] = 1;
    for (bit = 31; !(key->e >> bit); bit--) { }
    while (bit--) { bv_mul(x, x, x, n, inv, k); if ((key->e >> bit) & 1) bv_mul(x, x, s, n, inv, k); }
    bv_mul(x, x, one, n, inv, k);
    for (i = 0; i < len; i++) {
        bv_u8 have = (bv_u8)(x[(len - 1 - i) / 4] >> (8 * ((len - 1 - i) % 4))), want;
        if (i == 0) want = 0; else if (i == 1) want = 1; else if (i < len - 52) want = 0xFF; else if (i == len - 52) want = 0;
        else if (i < len - 32) want = pre[i - (len - 51)]; else want = hash[i - (len - 32)];
        if (have != want) return 0;
    }
    return 1;
}

/* ---- DER ---- */
struct bv_der { const bv_u8 *p; bv_u32 n; };                                /* what is left to read */
struct bv_tlv { bv_u8 tag; struct bv_der v, all; };                         /* one element: its contents, and with its header */
static int bv_next(struct bv_der *d, struct bv_tlv *t)
{
    bv_u32 len, h = 2, k;
    if (d->n < 2 || (d->p[0] & 0x1F) == 0x1F) return 0;
    len = d->p[1];
    if (len & 0x80) {
        k = len & 0x7F; if (!k || k > 4 || d->n < 2 + k) return 0;
        for (len = 0, h = 2 + k; k; k--) len = (len << 8) | d->p[h - k];
    }
    if (len > d->n - h) return 0;
    t->tag = d->p[0]; t->v.p = d->p + h; t->v.n = len; t->all.p = d->p; t->all.n = h + len;
    d->p += h + len; d->n -= h + len;
    return 1;
}
static int bv_want(struct bv_der *d, bv_u8 tag, struct bv_tlv *t) { return bv_next(d, t) && t->tag == tag; }
static int bv_is(const struct bv_der *a, const bv_u8 *b, bv_u32 n) { return a->n == n && bv_same(a->p, b, n); }
static const bv_u8 bv_oid_signed[9] = { 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x02 };
static const bv_u8 bv_oid_spc[10] = { 0x2b,0x06,0x01,0x04,0x01,0x82,0x37,0x02,0x01,0x04 };
static const bv_u8 bv_oid_sha256[9] = { 0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01 };
static const bv_u8 bv_oid_rsa[9] = { 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01 };
static const bv_u8 bv_oid_rsa_sha256[9] = { 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0b };
static const bv_u8 bv_oid_ctype[9] = { 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x09,0x03 };
static const bv_u8 bv_oid_digest[9] = { 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x09,0x04 };
static int bv_alg(struct bv_der *d, struct bv_der *oid)
{
    struct bv_tlv s, o; if (!bv_want(d, 0x30, &s) || !bv_want(&s.v, 0x06, &o)) return 0;
    *oid = o.v; return 1;
}

struct bv_cert { struct bv_der all, tbs, serial, issuer, subject, sig; int rsa_sha256; struct bv_key key; };
static int bv_cert_parse(const bv_u8 *p, bv_u32 n, struct bv_cert *c)
{
    struct bv_der d = { p, n }, t, oid, k; struct bv_tlv cert, x;
    if (!bv_want(&d, 0x30, &cert)) return 0;
    c->all = cert.all; d = cert.v;
    if (!bv_want(&d, 0x30, &x)) return 0;
    c->tbs = x.all; t = x.v;
    if (!bv_alg(&d, &oid)) return 0;
    c->rsa_sha256 = bv_is(&oid, bv_oid_rsa_sha256, 9);
    if (!bv_want(&d, 0x03, &x) || x.v.n < 2 || x.v.p[0]) return 0;
    c->sig.p = x.v.p + 1; c->sig.n = x.v.n - 1;
    if (!bv_next(&t, &x)) return 0;
    if (x.tag == 0xA0 && !bv_next(&t, &x)) return 0;
    if (x.tag != 0x02) return 0;
    c->serial = x.v;
    if (!bv_alg(&t, &oid) || !bv_want(&t, 0x30, &x)) return 0;
    c->issuer = x.all;
    if (!bv_want(&t, 0x30, &x) || !bv_want(&t, 0x30, &x)) return 0;         /* validity, subject */
    c->subject = x.all;
    if (!bv_want(&t, 0x30, &x)) return 0;
    t = x.v;
    if (!bv_alg(&t, &oid) || !bv_is(&oid, bv_oid_rsa, 9) || !bv_want(&t, 0x03, &x) || x.v.n < 2 || x.v.p[0]) return 0;
    k.p = x.v.p + 1; k.n = x.v.n - 1;
    if (!bv_want(&k, 0x30, &x)) return 0;
    k = x.v;
    if (!bv_want(&k, 0x02, &x)) return 0;
    while (x.v.n && !x.v.p[0]) { x.v.p++; x.v.n--; }
    c->key.n = x.v.p; c->key.nlen = x.v.n;
    if (!bv_want(&k, 0x02, &x) || !x.v.n || x.v.n > 4) return 0;
    for (c->key.e = 0; x.v.n; x.v.n--) c->key.e = (c->key.e << 8) | *x.v.p++;
    return 1;
}
static int bv_cert_signed_by(const struct bv_cert *c, const struct bv_cert *by)
{
    bv_u8 h[32];
    if (!c->rsa_sha256 || c->issuer.n != by->subject.n || !bv_same(c->issuer.p, by->subject.p, c->issuer.n)) return 0;
    bv_sha256(c->tbs.p, c->tbs.n, h);
    return bv_rsa(&by->key, c->sig.p, c->sig.n, h);
}

/* ---- EFI_SIGNATURE_LIST ---- */
static const bv_u8 bv_guid_x509[16] = { 0xa1,0x59,0xc0,0xa5,0xe4,0x94,0xa7,0x4a,0x87,0xb5,0xab,0x15,0x5c,0x2b,0xf0,0x72 };
static const bv_u8 bv_guid_sha256[16] = { 0x26,0x16,0xc4,0xc1,0x4c,0x50,0x92,0x40,0xac,0xa9,0x41,0xf9,0x36,0x93,0x43,0x28 };
struct bv_esl { const bv_u8 *p; bv_u32 n; const bv_u8 *type, *at; bv_u32 size, left; };
static void bv_esl_open(struct bv_esl *e, const bv_u8 *p, bv_u32 n) { e->p = p; e->n = n; e->left = 0; e->type = e->at = 0; e->size = 0; }
/* The next entry: 1, the end: 0, a broken list: -1 */
static int bv_esl_next(struct bv_esl *e, const bv_u8 **data, bv_u32 *len)
{
    while (e->left < e->size || !e->left) {
        bv_u32 all, head;
        if (e->left) return -1;
        if (!e->n) return 0;
        if (e->n < 28) return -1;
        all = bv_le(e->p + 16, 4); head = bv_le(e->p + 20, 4); e->size = bv_le(e->p + 24, 4);
        if (all < 28 || all > e->n || head > all - 28 || e->size <= 16 || (all - 28 - head) % e->size) return -1;
        e->type = e->p; e->at = e->p + 28 + head; e->left = all - 28 - head; e->p += all; e->n -= all;
    }
    *data = e->at + 16; *len = e->size - 16; e->at += e->size; e->left -= e->size;
    return 1;
}
/* The number of entries in a list, or -1 when it is broken. */
static int bc250_esl_count(const bv_u8 *p, bv_u32 n)
{
    struct bv_esl e; const bv_u8 *d; bv_u32 l; int r, c = 0;
    bv_esl_open(&e, p, n); while ((r = bv_esl_next(&e, &d, &l)) > 0) c++;
    return r < 0 ? -1 : c;
}
static int bv_listed(const struct bv_der *list, const bv_u8 *type, const bv_u8 *p, bv_u32 n)
{
    struct bv_esl e; const bv_u8 *d; bv_u32 l;
    bv_esl_open(&e, list->p, list->n);
    while (bv_esl_next(&e, &d, &l) > 0) if (bv_same(e.type, type, 16) && l == n && bv_same(d, p, n)) return 1;
    return 0;
}

/* ---- the file ---- */
struct bv_pe { bv_u32 sum, dir, sig, siglen; };                             /* offsets: checksum, security directory, signatures */
static int bv_pe_parse(const bv_u8 *f, bv_u32 n, struct bv_pe *p)
{
    bv_u32 o, m;
    if (n < 0x40 || f[0] != 'M' || f[1] != 'Z') return 0;
    o = bv_le(f + 0x3C, 4);
    if (o > n || n - o < 24 + 168 || !bv_same(f + o, (const bv_u8 *)"PE\0\0", 4)) return 0;
    o += 24; m = bv_le(f + o, 2);
    if (m != 0x20B || bv_le(f + o + 108, 4) < 5) return 0;                  /* PE32+ with a security directory */
    p->sum = o + 64; p->dir = o + 144; p->sig = bv_le(f + p->dir, 4); p->siglen = bv_le(f + p->dir + 4, 4);
    return 1;
}
/* The Authenticode hash. The signatures must be the end of the file, so that everything before them is hashed. */
static void bv_pe_hash(const bv_u8 *f, const struct bv_pe *p, bv_u8 out[32])
{
    struct bv_sha s; bv_sha_init(&s);
    bv_sha_add(&s, f, p->sum); bv_sha_add(&s, f + p->sum + 4, p->dir - p->sum - 4); bv_sha_add(&s, f + p->dir + 8, p->sig - p->dir - 8);
    bv_sha_end(&s, out);
}

static int bv_trusted(struct bv_cert *leaf, const struct bv_der *bag, const struct bv_der *db, const struct bv_der *dbx)
{
    struct bv_cert cur = *leaf, c; unsigned depth;
    for (depth = 0; depth < 5; depth++) {
        struct bv_esl e; const bv_u8 *d; bv_u32 l; struct bv_der b = *bag; struct bv_tlv t; int up = 0;
        if (bv_listed(dbx, bv_guid_x509, cur.all.p, cur.all.n)) return BC250_VERIFY_REVOKED;
        if (bv_listed(db, bv_guid_x509, cur.all.p, cur.all.n)) return BC250_VERIFY_OK;
        bv_esl_open(&e, db->p, db->n);
        while (bv_esl_next(&e, &d, &l) > 0)
            if (bv_same(e.type, bv_guid_x509, 16) && bv_cert_parse(d, l, &c) && bv_cert_signed_by(&cur, &c))
                return bv_listed(dbx, bv_guid_x509, c.all.p, c.all.n) ? BC250_VERIFY_REVOKED : BC250_VERIFY_OK;
        while (!up && b.n && bv_next(&b, &t))
            if (t.tag == 0x30 && bv_cert_parse(t.all.p, t.all.n, &c) && !(c.all.n == cur.all.n && bv_same(c.all.p, cur.all.p, c.all.n)) && bv_cert_signed_by(&cur, &c)) up = 1;
        if (!up) break;
        cur = c;
    }
    return BC250_VERIFY_UNTRUSTED;
}

/* One PKCS #7 signature of the file with this hash. */
static int bv_pkcs7(const bv_u8 *p, bv_u32 n, const bv_u8 pe[32], const struct bv_der *db, const struct bv_der *dbx)
{
    struct bv_der d = { p, n }, s, oid, bag = { 0, 0 }, in, serial, issuer, sig; struct bv_tlv t, spc, attrs, a; struct bv_cert leaf; struct bv_sha h;
    bv_u8 content[32], hash[32], set = 0x31; int seen = 0, found = 0;
    if (!bv_want(&d, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    d = t.v;
    if (!bv_want(&d, 0x06, &t) || !bv_is(&t.v, bv_oid_signed, 9) || !bv_want(&d, 0xA0, &t)) return BC250_VERIFY_UNSIGNED;
    d = t.v;
    if (!bv_want(&d, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    s = t.v;
    if (!bv_want(&s, 0x02, &t) || !bv_want(&s, 0x31, &t) || !bv_want(&s, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    d = t.v;                                                                /* what is signed: SpcIndirectDataContent */
    if (!bv_want(&d, 0x06, &t) || !bv_is(&t.v, bv_oid_spc, 10) || !bv_want(&d, 0xA0, &t)) return BC250_VERIFY_UNSIGNED;
    d = t.v;
    if (!bv_want(&d, 0x30, &spc)) return BC250_VERIFY_UNSIGNED;
    in = spc.v;
    if (!bv_want(&in, 0x30, &t) || !bv_want(&in, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    in = t.v;
    if (!bv_alg(&in, &oid) || !bv_is(&oid, bv_oid_sha256, 9) || !bv_want(&in, 0x04, &t) || t.v.n != 32) return BC250_VERIFY_UNSIGNED;
    if (!bv_same(t.v.p, pe, 32)) return BC250_VERIFY_CHANGED;
    bv_sha256(spc.v.p, spc.v.n, content);

    if (!bv_next(&s, &t)) return BC250_VERIFY_UNSIGNED;
    if (t.tag == 0xA0) { bag = t.v; if (!bv_next(&s, &t)) return BC250_VERIFY_UNSIGNED; }
    if (t.tag == 0xA1 && !bv_next(&s, &t)) return BC250_VERIFY_UNSIGNED;
    if (t.tag != 0x31) return BC250_VERIFY_UNSIGNED;
    d = t.v;                                                                /* the one signer */
    if (!bv_want(&d, 0x30, &t) || d.n) return BC250_VERIFY_UNSIGNED;
    s = t.v;
    if (!bv_want(&s, 0x02, &t) || !bv_want(&s, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    d = t.v;
    if (!bv_want(&d, 0x30, &t)) return BC250_VERIFY_UNSIGNED;
    issuer = t.all;
    if (!bv_want(&d, 0x02, &t)) return BC250_VERIFY_UNSIGNED;
    serial = t.v;
    if (!bv_alg(&s, &oid) || !bv_is(&oid, bv_oid_sha256, 9) || !bv_want(&s, 0xA0, &attrs)) return BC250_VERIFY_UNSIGNED;
    if (!bv_alg(&s, &oid) || !(bv_is(&oid, bv_oid_rsa, 9) || bv_is(&oid, bv_oid_rsa_sha256, 9)) || !bv_want(&s, 0x04, &t)) return BC250_VERIFY_UNSIGNED;
    sig = t.v;
    d = attrs.v;                                                            /* they must name the content and its hash, once */
    while (d.n) {
        struct bv_der q; struct bv_tlv v;
        if (!bv_want(&d, 0x30, &a)) return BC250_VERIFY_UNSIGNED;
        q = a.v;
        if (!bv_want(&q, 0x06, &t) || !bv_want(&q, 0x31, &v)) return BC250_VERIFY_UNSIGNED;
        q = v.v;
        if (bv_is(&t.v, bv_oid_digest, 9)) { if ((seen & 1) || !bv_want(&q, 0x04, &v) || !bv_is(&v.v, content, 32)) return BC250_VERIFY_BADSIG; seen |= 1; }
        if (bv_is(&t.v, bv_oid_ctype, 9)) { if ((seen & 2) || !bv_want(&q, 0x06, &v) || !bv_is(&v.v, bv_oid_spc, 10)) return BC250_VERIFY_BADSIG; seen |= 2; }
    }
    if (seen != 3) return BC250_VERIFY_BADSIG;
    d = bag;
    while (!found && d.n && bv_next(&d, &t))
        if (t.tag == 0x30 && bv_cert_parse(t.all.p, t.all.n, &leaf) && leaf.serial.n == serial.n && bv_same(leaf.serial.p, serial.p, serial.n) &&
            leaf.issuer.n == issuer.n && bv_same(leaf.issuer.p, issuer.p, issuer.n)) found = 1;
    if (!found) return BC250_VERIFY_BADSIG;
    bv_sha_init(&h); bv_sha_add(&h, &set, 1); bv_sha_add(&h, attrs.all.p + 1, attrs.all.n - 1); bv_sha_end(&h, hash);   /* signed as a SET */
    if (!bv_rsa(&leaf.key, sig.p, sig.n, hash)) return BC250_VERIFY_BADSIG;
    return bv_trusted(&leaf, &bag, db, dbx);
}

/* The whole check. A file may carry more than one signature: one good one is enough, but a refusal by dbx is final. */
static int bc250_verify(const bv_u8 *f, bv_u32 n, const bv_u8 *db, bv_u32 dbn, const bv_u8 *dbx, bv_u32 dbxn)
{
    struct bv_pe p; struct bv_der good = { db, dbn }, bad = { dbx, dbxn }; bv_u8 hash[32]; bv_u32 at; int best = BC250_VERIFY_UNSIGNED, ok = 0;
    if (!bv_pe_parse(f, n, &p)) return BC250_VERIFY_BADPE;
    if (!p.siglen) return BC250_VERIFY_UNSIGNED;
    if (p.sig < p.dir + 8 || p.sig > n || p.siglen != n - p.sig || (p.sig & 7)) return BC250_VERIFY_BADPE;
    if (bc250_esl_count(db, dbn) < 1 || (dbxn && bc250_esl_count(dbx, dbxn) < 0)) return BC250_VERIFY_UNTRUSTED;
    bv_pe_hash(f, &p, hash);
    if (bv_listed(&bad, bv_guid_sha256, hash, 32)) return BC250_VERIFY_REVOKED;
    for (at = p.sig; n - at >= 8; ) {
        bv_u32 len = bv_le(f + at, 4), step;
        if (len < 8 || len > n - at) break;
        if (bv_le(f + at + 4, 2) == 0x0200 && bv_le(f + at + 6, 2) == 0x0002) {
            int r = bv_pkcs7(f + at + 8, len - 8, hash, &good, &bad);
            if (r == BC250_VERIFY_REVOKED) return r;
            if (r == BC250_VERIFY_OK) ok = 1; else best = r;
        }
        step = (len + 7) & ~7u;
        if (step > n - at) break;
        at += step;
    }
    return ok ? BC250_VERIFY_OK : best;
}
#endif
