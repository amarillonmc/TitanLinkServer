#pragma once

#define MAX_COLUMNS 100

class CQuery
{
public:
    CQuery();
    ~CQuery();
    BOOL Connect();
    void Disconnect();

    BOOL ExecQuery(const char* format, ...);
    static void FormatSql(char* target, size_t size, const char* format, ...);
    void Close();
    SQLRETURN Fetch();
    int AffectedRows() const;
    bool StatementHasNativeError(SQLINTEGER code) const;

    void GetAsString(const char* column, char* target, int size);
    template<size_t N> void GetAsString(const char* column, char (&target)[N])
    {
        GetAsString(column, target, N);
    }
    DWORD GetAsInteger(const char* column);
    __int64 GetAsInteger64(const char* column);
    float GetAsFloat(const char* column);
    int GetResult(int index);

    int GetAsBinary(const char* sql, BYTE* target, size_t capacity);
    template<size_t N> int GetAsBinary(const char* sql, BYTE (&target)[N])
    {
        return GetAsBinary(sql, target, N);
    }
    BOOL SetAsBinary(const char* sql, const BYTE* source, size_t size);
    BOOL BeginTransaction();
    BOOL EndTransaction(bool commit);

private:
    CQuery(const CQuery&);
    CQuery& operator=(const CQuery&);
    BOOL StartStatement();
    void ReleaseStatement();
    void Diagnose(SQLSMALLINT type, SQLHANDLE handle);
    int FindIndex(const char* column) const;

    CRITICAL_SECTION m_lock;
    bool m_open;
    bool m_broken;
    bool m_transaction;
    SQLHENV m_env;
    SQLHDBC m_dbc;
    SQLHSTMT m_stmt;
    SQLSMALLINT m_columns;
    SQLCHAR m_names[MAX_COLUMNS][65];
    char m_values[MAX_COLUMNS][256];
    SQLLEN m_lengths[MAX_COLUMNS];
};
