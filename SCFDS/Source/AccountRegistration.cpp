#include "stdafx.h"
#include "JSProtocol.h"
#include "AccountRegistration.h"
#include <bcrypt.h>
#pragma comment(lib, "bcrypt.lib")

namespace {
bool AlphaNumeric(char c)
{
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
}

template<size_t N> bool ValidField(const char (&value)[N])
{
    size_t length = strnlen_s(value, N);
    if (length == 0 || length == N) return false;
    for (size_t i = 0; i < length; ++i) {
        if (value[i] < '!' || value[i] > '~') return false;
    }
    for (size_t i = length + 1; i < N; ++i) if (value[i]) return false;
    return true;
}

bool ValidEmail(const char* email)
{
    const char* at = strchr(email, '@');
    if (!at || at == email || !AlphaNumeric(*email) || !AlphaNumeric(at[-1]) || !strchr(at + 1, '.')) return false;
    // Match the TT WebEngine address alphabet and domain labels so its recovery form accepts this address.
    for (const char* p = email; p < at; ++p) {
        if (!AlphaNumeric(*p) && *p != '-' && *p != '_' && *p != '.') return false;
    }
    for (const char* label = at + 1; *label;) {
        const char* end = label + strcspn(label, ".");
        if (end - label < 2 || !AlphaNumeric(*label) || !AlphaNumeric(end[-1])) return false;
        for (const char* p = label + 1; p < end - 1; ++p) {
            if (AlphaNumeric(*p)) continue;
            if (label == at + 1 && *p == '-') continue;
            if (label != at + 1 && p == label + 1 && (*p == '-' || *p == '_')) continue;
            return false;
        }
        if (!*end) return true;
        if (!end[1]) return false;
        label = end + 1;
    }
    return false;
}

bool ValidCredentials(const TTRegistrationFields& fields)
{
    if (!ValidField(fields.account) || !ValidField(fields.password) ||
        !ValidField(fields.email) || !ValidField(fields.deletionPin)) return false;
    for (const char* p = fields.account; *p; ++p) if (!AlphaNumeric(*p) && *p != '_') return false;
    for (int i = 0; i < 7; ++i) if (fields.deletionPin[i] < '0' || fields.deletionPin[i] > '9') return false;
    return ValidEmail(fields.email);
}

const DWORD WindowMs = 60000;
struct AttemptWindow { DWORD ip, started; unsigned attempts; };
AttemptWindow sources[64] = {}, total = {};
SRWLOCK attemptsLock = SRWLOCK_INIT;

bool AllowAttempt(DWORD ip)
{
    const DWORD now = GetTickCount();
    AcquireSRWLockExclusive(&attemptsLock);
    if (!total.attempts || now - total.started >= WindowMs) {
        total.started = now;
        total.attempts = 0;
    }
    AttemptWindow* slot = NULL;
    for (size_t i = 0; i < _countof(sources); ++i) {
        AttemptWindow& entry = sources[i];
        if (entry.attempts && now - entry.started < WindowMs) {
            if (entry.ip == ip) { slot = &entry; break; }
        } else if (!slot) slot = &entry;
    }
    bool allowed = false;
    if (slot && total.attempts < 64) {
        if (!slot->attempts || now - slot->started >= WindowMs) {
            slot->ip = ip;
            slot->started = now;
            slot->attempts = 0;
        }
        if (slot->attempts < 8) { ++total.attempts; ++slot->attempts; allowed = true; }
    }
    ReleaseSRWLockExclusive(&attemptsLock);
    return allowed;
}

template<size_t N> void ToHex(const BYTE (&value)[N], char (&hex)[N*2+1])
{
    const char digits[] = "0123456789ABCDEF";
    for (size_t i = 0; i < N; ++i) {
        hex[2*i] = digits[value[i] >> 4];
        hex[2*i + 1] = digits[value[i] & 15];
    }
    hex[N*2] = 0;
}

BYTE CreateAccount(CQuery& db, const TTRegistrationFields& fields)
{
    BYTE salt[16], digest[32];
    ULONG suffix;
    if (BCryptGenRandom(NULL, salt, sizeof(salt), BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0 ||
        BCryptGenRandom(NULL, reinterpret_cast<BYTE*>(&suffix), sizeof(suffix), BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0)
        return TTRegisterUnavailable;
    BCRYPT_ALG_HANDLE algorithm = NULL;
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, BCRYPT_ALG_HANDLE_HMAC_FLAG) < 0)
        return TTRegisterUnavailable;
    const int iterations = 600000;
    NTSTATUS status = BCryptDeriveKeyPBKDF2(algorithm, (PUCHAR)fields.password, (ULONG)strlen(fields.password),
        salt, sizeof(salt), iterations, digest, sizeof(digest), 0);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    if (status < 0) return TTRegisterUnavailable;

    char saltHex[33], digestHex[65], serial[14];
    ToHex(salt, saltHex);
    ToHex(digest, digestHex);
    SecureZeroMemory(digest, sizeof(digest));
    sprintf_s(serial, "%s%06lu", fields.deletionPin, suffix % 1000000);

    // The unique account key also protects existing credentials against simultaneous registrations.
    // SQLRowCount distinguishes an inserted row from a filtered duplicate without a second SELECT.
    const BOOL executed = db.ExecQuery(
        "INSERT INTO MEMB_INFO (memb___id,memb_name,memb__pwd,pwd_salt,pwd_iterations,sno__numb,mail_addr,bloc_code,ctl1_code) "
        "SELECT '%s','%s',UNHEX('%s'),UNHEX('%s'),%d,'%s','%s','0','0' FROM DUAL "
        "WHERE NOT EXISTS (SELECT 1 FROM MEMB_INFO WHERE memb___id='%s' OR mail_addr='%s')",
        fields.account, fields.account, digestHex, saltHex, iterations, serial, fields.email, fields.account, fields.email);
    const int affected = executed ? db.AffectedRows() : -1;
    const bool duplicate = !executed && db.StatementHasNativeError(1062);
    db.Close();
    SecureZeroMemory(digestHex, sizeof(digestHex));
    SecureZeroMemory(serial, sizeof(serial));
    if (affected == 1) return TTRegisterCreated;
    return affected == 0 || duplicate ? TTRegisterDuplicate : TTRegisterUnavailable;
}
}

void TTRegistrationOnRequest(cJoinServer* server, int connection, TTRegisterAtJoin& request)
{
    TTRegisterJoinResult reply = {0xC1, sizeof(reply), TTRegisterLink, request.index, request.requestId, TTRegisterDisabled};
    if (server->EnableClientRegistration && server->eObj[connection].m_wServerCode >= 0) {
        if (!ValidField(request.ip) || inet_addr(request.ip) == INADDR_NONE || !request.requestId) reply.result = TTRegisterInvalid;
        else if (!AllowAttempt(inet_addr(request.ip))) reply.result = TTRegisterThrottled;
        else if (!ValidCredentials(request.fields)) reply.result = TTRegisterInvalid;
        else reply.result = CreateAccount(server->db, request.fields);
    }
    SecureZeroMemory(&request.fields, sizeof(request.fields));
    server->DataSend(connection, reinterpret_cast<BYTE*>(&reply), sizeof(reply));
}
