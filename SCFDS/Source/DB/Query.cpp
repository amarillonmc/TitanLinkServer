#include "stdafx.h"
#include "Query.h"
#include "../Log.h"
#include <string>
#include <vector>

namespace {
std::string Ini(const char* key, const char* fallback)
{
    char value[1024];
    GetPrivateProfileStringA("MySQL", key, fallback, value, sizeof(value), ".\\Config.ini");
    return value;
}

std::string OdbcValue(const std::string& value)
{
    if (value.find_first_of(";{}") == std::string::npos &&
        (value.empty() || (value.front() != ' ' && value.back() != ' '))) return value;
    std::string out("{");
    for (size_t i = 0; i < value.size(); ++i) {
        out += value[i];
        if (value[i] == '}') out += '}';
    }
    return out + '}';
}

// The old protocol code supplies integer values, quoted game strings and a
// few server-generated ORDER BY fragments. Encode values independently of
// the connection's backslash escaping and SQL mode.
std::string FormatStatement(const char* format, va_list args)
{
    static const char digits[] = "0123456789abcdef";
    std::string sql;
    for (const char* p = format; *p; ++p) {
        if (strncmp(p, "'%s'", 4) == 0) {
            const unsigned char* value = reinterpret_cast<const unsigned char*>(va_arg(args, const char*));
            if (!value) return "";
            sql += "CAST(X'";
            for (; *value; ++value) {
                sql += digits[*value >> 4];
                sql += digits[*value & 15];
            }
            sql += "' AS CHAR CHARACTER SET gbk)";
            p += 3;
        } else if (*p == '%') {
            switch (*++p) {
            case 'd': {
                char number[32];
                _snprintf_s(number, sizeof(number), _TRUNCATE, "%d", va_arg(args, int));
                sql += number;
                break;
            }
            case 's': {
                const char* fragment = va_arg(args, const char*);
                if (!fragment) return "";
                sql += fragment;
                break;
            }
            case '%': sql += '%'; break;
            default: return "";
            }
        } else {
            sql += *p;
        }
    }
    return sql;
}
}

CQuery::CQuery() : m_open(false), m_broken(false), m_transaction(false), m_env(NULL),
    m_dbc(NULL), m_stmt(NULL), m_columns(0)
{
    InitializeCriticalSection(&m_lock);
    if (SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_ENV, SQL_NULL_HANDLE, &m_env)))
        SQLSetEnvAttr(m_env, SQL_ATTR_ODBC_VERSION, (SQLPOINTER)SQL_OV_ODBC3, 0);
}

CQuery::~CQuery()
{
    Disconnect();
    if (m_env) SQLFreeHandle(SQL_HANDLE_ENV, m_env);
    DeleteCriticalSection(&m_lock);
}

BOOL CQuery::Connect()
{
    Disconnect();
    const std::string database = Ini("Database", ""), user = Ini("User", "");
    if (!m_env || database.empty() || user.empty()) {
        LogAddC(2, "[MySQL] Configure Database and User in the [MySQL] section.");
        return FALSE;
    }
    char secret[1024] = {};
    DWORD length = GetEnvironmentVariableA("TT_MYSQL_PASSWORD", secret, sizeof(secret));
    if (length >= sizeof(secret)) return FALSE;
    std::string password = length ? secret : Ini("Password", "");
    SecureZeroMemory(secret, sizeof(secret));
    std::string connection = "DRIVER=" + OdbcValue(Ini("Driver", "MySQL ODBC 8.0 ANSI Driver"))
        + ";SERVER=" + OdbcValue(Ini("Host", "127.0.0.1")) + ";PORT=" + OdbcValue(Ini("Port", "3306"))
        + ";DATABASE=" + OdbcValue(database) + ";UID=" + OdbcValue(user) + ";PWD=" + OdbcValue(password)
        + ";CHARSET=gbk;"; // SQL_C_CHAR results must fit the same CP936 fields as incoming game strings.
    if (!password.empty()) SecureZeroMemory(&password[0], password.size());
    if (!SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_DBC, m_env, &m_dbc))) return FALSE;
    SQLSetConnectAttr(m_dbc, SQL_ATTR_LOGIN_TIMEOUT, (SQLPOINTER)10, 0);
    SQLRETURN result = SQLDriverConnectA(m_dbc, NULL, (SQLCHAR*)connection.c_str(), SQL_NTS,
        NULL, 0, NULL, SQL_DRIVER_NOPROMPT);
    SecureZeroMemory(&connection[0], connection.size());
    if (!SQL_SUCCEEDED(result)) {
        Diagnose(SQL_HANDLE_DBC, m_dbc);
        Disconnect();
        return FALSE;
    }
    if (!SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_STMT, m_dbc, &m_stmt))) {
        Disconnect();
        return FALSE;
    }
    m_broken = false;
    return TRUE;
}

void CQuery::Disconnect()
{
    if (m_stmt) SQLFreeHandle(SQL_HANDLE_STMT, m_stmt);
    if (m_dbc) {
        SQLDisconnect(m_dbc);
        SQLFreeHandle(SQL_HANDLE_DBC, m_dbc);
    }
    m_stmt = NULL;
    m_dbc = NULL;
}

void CQuery::Diagnose(SQLSMALLINT type, SQLHANDLE handle)
{
    SQLCHAR state[6] = {}, message[SQL_MAX_MESSAGE_LENGTH] = {};
    SQLINTEGER nativeCode;
    SQLSMALLINT length;
    for (SQLSMALLINT row = 1; SQL_SUCCEEDED(SQLGetDiagRecA(type, handle, row, state,
            &nativeCode, message, sizeof(message), &length)); ++row) {
        LogAddC(2, "[MySQL] SQLSTATE %s (%ld): %.320s", state, (long)nativeCode, message);
        if (state[0] == '0' && state[1] == '8') m_broken = true;
    }
}

void CQuery::ReleaseStatement()
{
    if (m_stmt) {
        SQLFreeStmt(m_stmt, SQL_CLOSE);
        SQLFreeStmt(m_stmt, SQL_UNBIND);
        SQLFreeStmt(m_stmt, SQL_RESET_PARAMS);
    }
    m_columns = 0;
    m_open = false;
}

BOOL CQuery::StartStatement()
{
    EnterCriticalSection(&m_lock);
    // Legacy callers may issue a second query before closing the previous one.
    if (m_open) {
        ReleaseStatement();
        LeaveCriticalSection(&m_lock); // release the previous statement's lock
    }
    if (m_broken && !m_transaction) Connect();
    m_columns = 0;
    m_open = true;
    ZeroMemory(m_values, sizeof(m_values));
    return m_stmt && !m_broken;
}

void CQuery::Close()
{
    EnterCriticalSection(&m_lock);
    if (m_open) {
        ReleaseStatement();
        LeaveCriticalSection(&m_lock);
    }
    LeaveCriticalSection(&m_lock);
}

void CQuery::FormatSql(char* target, size_t size, const char* format, ...)
{
    if (!size) return;
    va_list args;
    va_start(args, format);
    const std::string sql = FormatStatement(format, args);
    va_end(args);
    target[0] = 0;
    if (sql.size() < size) memcpy(target, sql.c_str(), sql.size() + 1);
}

BOOL CQuery::ExecQuery(const char* format, ...)
{
    if (!StartStatement()) return FALSE;
    va_list args;
    va_start(args, format);
    const std::string sql = FormatStatement(format, args);
    va_end(args);
    if (sql.empty()) return FALSE;
    SQLRETURN result = SQLExecDirectA(m_stmt, (SQLCHAR*)sql.c_str(), SQL_NTS);
    if (!SQL_SUCCEEDED(result) && result != SQL_NO_DATA) {
        Diagnose(SQL_HANDLE_STMT, m_stmt);
        return FALSE;
    }
    if (!SQL_SUCCEEDED(SQLNumResultCols(m_stmt, &m_columns)) || m_columns > MAX_COLUMNS) {
        m_columns = 0;
        return FALSE;
    }
    for (SQLUSMALLINT i = 0; i < m_columns; ++i) {
        if (!SQL_SUCCEEDED(SQLBindCol(m_stmt, i+1, SQL_C_CHAR, m_values[i], sizeof(m_values[i]), &m_lengths[i])) ||
            !SQL_SUCCEEDED(SQLDescribeColA(m_stmt, i+1, m_names[i], sizeof(m_names[i]), NULL, NULL, NULL, NULL, NULL))) {
            m_columns = 0;
            return FALSE;
        }
    }
    return TRUE;
}

int CQuery::AffectedRows() const
{
    SQLLEN rows = -1;
    return m_open && SQL_SUCCEEDED(SQLRowCount(m_stmt, &rows)) ? static_cast<int>(rows) : -1;
}

bool CQuery::StatementHasNativeError(SQLINTEGER code) const
{
    SQLINTEGER nativeCode;
    SQLCHAR state[6], message[2];
    SQLSMALLINT length;
    for (SQLSMALLINT i = 1; m_open && SQL_SUCCEEDED(SQLGetDiagRecA(SQL_HANDLE_STMT, m_stmt, i,
            state, &nativeCode, message, sizeof(message), &length)); ++i) {
        if (nativeCode == code) return true;
    }
    return false;
}

SQLRETURN CQuery::Fetch()
{
    if (!m_open || m_columns == 0) return SQL_NO_DATA;
    SQLRETURN result = SQLFetch(m_stmt);
    if (SQL_SUCCEEDED(result)) return SQL_SUCCESS;
    if (result != SQL_NO_DATA) Diagnose(SQL_HANDLE_STMT, m_stmt);
    return SQL_NO_DATA;
}

int CQuery::FindIndex(const char* name) const
{
    for (int i = 0; i < m_columns; ++i)
        if (_stricmp((const char*)m_names[i], name) == 0 && m_lengths[i] != SQL_NULL_DATA) return i;
    return -1;
}

void CQuery::GetAsString(const char* column, char* target, int size)
{
    if (size <= 0) return;
    const int i = FindIndex(column);
    if (i < 0) memset(target, 0, size);
    else strncpy(target, m_values[i], size); // some wire fields use the entire fixed-width buffer
}
DWORD CQuery::GetAsInteger(const char* column)
{
    const int i=FindIndex(column);
    return i<0 ? (DWORD)-1 : (DWORD)_atoi64(m_values[i]);
}
__int64 CQuery::GetAsInteger64(const char* column)
{
    const int i=FindIndex(column);
    return i<0 ? -1 : _atoi64(m_values[i]);
}
float CQuery::GetAsFloat(const char* column)
{
    const int i=FindIndex(column);
    return i<0 ? -1 : (float)atof(m_values[i]);
}
int CQuery::GetResult(int index)
{
    return index>=0 && index<m_columns && m_lengths[index]!=SQL_NULL_DATA ? atoi(m_values[index]) : 0;
}

int CQuery::GetAsBinary(const char* sql, BYTE* target, size_t capacity)
{
    if (!StartStatement() || !*sql) return -1;
    if (!SQL_SUCCEEDED(SQLExecDirectA(m_stmt, (SQLCHAR*)sql, SQL_NTS))) {
        Diagnose(SQL_HANDLE_STMT, m_stmt);
        return -1;
    }
    SQLRETURN result = SQLFetch(m_stmt);
    if (result == SQL_NO_DATA) return -1;
    if (!SQL_SUCCEEDED(result)) { Diagnose(SQL_HANDLE_STMT, m_stmt); return -1; }
    SQLLEN length = 0;
    result = SQLGetData(m_stmt, 1, SQL_C_BINARY, target, (SQLLEN)capacity, &length);
    if (length == SQL_NULL_DATA) return 0;
    if (!SQL_SUCCEEDED(result) || length < 0 || (size_t)length > capacity) {
        LogAddC(2, "[MySQL] Could not read a binary field into %u bytes", (unsigned)capacity);
        return -1;
    }
    return (int)length;
}

BOOL CQuery::SetAsBinary(const char* sql, const BYTE* value, size_t size)
{
    if (!StartStatement() || !*sql) return FALSE;
    SQLLEN length = (SQLLEN)size;
    SQLRETURN result = SQLBindParameter(m_stmt, 1, SQL_PARAM_INPUT, SQL_C_BINARY,
        SQL_LONGVARBINARY, size ? size : 1, 0, (SQLPOINTER)value, size, &length);
    if (SQL_SUCCEEDED(result)) result=SQLExecDirectA(m_stmt, (SQLCHAR*)sql, SQL_NTS);
    SQLFreeStmt(m_stmt, SQL_RESET_PARAMS);
    if (!SQL_SUCCEEDED(result) && result != SQL_NO_DATA) {
        Diagnose(SQL_HANDLE_STMT, m_stmt);
        return FALSE;
    }
    return TRUE;
}

BOOL CQuery::BeginTransaction()
{
    EnterCriticalSection(&m_lock);
    if (m_transaction || (!m_stmt && !Connect()) ||
        !SQL_SUCCEEDED(SQLSetConnectAttr(m_dbc, SQL_ATTR_AUTOCOMMIT, (SQLPOINTER)SQL_AUTOCOMMIT_OFF, 0))) {
        LeaveCriticalSection(&m_lock);
        return FALSE;
    }
    m_transaction = true;
    return TRUE;
}
BOOL CQuery::EndTransaction(bool commit)
{
    Close();
    const SQLRETURN result = SQLEndTran(SQL_HANDLE_DBC, m_dbc, commit ? SQL_COMMIT : SQL_ROLLBACK);
    if (!SQL_SUCCEEDED(result)) Diagnose(SQL_HANDLE_DBC, m_dbc);
    if (!SQL_SUCCEEDED(result) || !SQL_SUCCEEDED(SQLSetConnectAttr(m_dbc, SQL_ATTR_AUTOCOMMIT, (SQLPOINTER)SQL_AUTOCOMMIT_ON, 0))) {
        m_broken=true;
    }
    m_transaction=false;
    LeaveCriticalSection(&m_lock);
    return SQL_SUCCEEDED(result);
}
