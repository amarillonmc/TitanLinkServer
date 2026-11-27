#requires -Version 7.2
# The client reads its usual MySQL option file / login path.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9_]{1,10}$')] [string]$Account,
    [Security.SecureString]$Password,
    [Security.SecureString]$DeletionPin,
    [Parameter(Mandatory)] [string]$Database,
    [string]$MySql = 'mysql',
    [string]$Server = '127.0.0.1',
    [Parameter(Mandatory)] [ValidateRange(1,65535)] [int]$Port,
    [string]$User,
    [string]$LoginPath
)
$ErrorActionPreference = 'Stop'
if (-not $Password) {
    $Password = Read-Host 'Game password (1-10 printable ASCII characters)' -AsSecureString
    if (-not $DeletionPin) { $DeletionPin = Read-Host 'Game deletion PIN (7 digits)' -AsSecureString }
}
$credential = [Net.NetworkCredential]::new('', $Password)
$plain = $credential.Password
if ($plain -cnotmatch '^[\x21-\x7e]{1,10}$') { throw 'The S6 client accepts 1-10 printable ASCII password characters.' }
$passwordBytes = [Text.Encoding]::ASCII.GetBytes($plain)
$plain = $null
try {
    if ($DeletionPin) {
        $pin = [Net.NetworkCredential]::new('', $DeletionPin).Password
        if ($pin -cnotmatch '\A[0-9]{7}\z') { throw 'The S6 game deletion PIN must contain seven digits.' }
    }
    else {
        $pin = [Security.Cryptography.RandomNumberGenerator]::GetInt32(10000000).ToString('D7')
    }
    $personalId = $pin + [Security.Cryptography.RandomNumberGenerator]::GetInt32(1000000).ToString('D6')
    $salt = [Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
    $iterations = 600000
    $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2(
        $passwordBytes, $salt, $iterations, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    $saltHex = [Convert]::ToHexString($salt)
    $hashHex = [Convert]::ToHexString($hash)
    $accountHex = [Convert]::ToHexString([Text.Encoding]::ASCII.GetBytes($Account))
    $options = @()
    if ($LoginPath) { $options += "--login-path=$LoginPath" }
    $options += @('--protocol=TCP', "--host=$Server", "--port=$Port", "--database=$Database", '--batch')
    if ($User) { $options += "--user=$User" }
    $id = "CONVERT(UNHEX('$accountHex') USING ascii)"
    $sql = "INSERT INTO MEMB_INFO (memb___id,memb_name,memb__pwd,pwd_salt,pwd_iterations,sno__numb,bloc_code,ctl1_code)
            VALUES ($id,$id,UNHEX('$hashHex'),UNHEX('$saltHex'),$iterations,'$personalId','0','0');"
    $sql | & $MySql @options
    if ($LASTEXITCODE -ne 0) { throw "Account creation failed (mysql exit $LASTEXITCODE)." }
    Write-Output "Created game account $Account."
}
finally {
    [Array]::Clear($passwordBytes, 0, $passwordBytes.Length)
}

