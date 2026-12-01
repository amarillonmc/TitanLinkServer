#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[a-zA-Z0-9_]{1,64}$')] [string]$Database,
    [Parameter(Mandatory)] [ValidateRange(1,65535)] [int]$Port,
    [string]$Server = '127.0.0.1',
    [string]$MySql = 'mysql',
    [string]$User,
    [string]$LoginPath,
    [switch]$CreateDatabase
)
$ErrorActionPreference = 'Stop'
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$options = @()
if ($LoginPath) { $options += "--login-path=$LoginPath" }
$options += @('--protocol=TCP', "--host=$Server", "--port=$Port", '--default-character-set=utf8mb4', '--batch')
if ($User) { $options += "--user=$User" }

if ($CreateDatabase) {
    $createSql = 'CREATE DATABASE IF NOT EXISTS `{0}` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;' -f $Database
    $createSql | & $MySql @options
    if ($LASTEXITCODE -ne 0) { throw "Creating database failed (mysql exit $LASTEXITCODE)." }
}
foreach ($scriptName in @('schema.sql','routines.sql','castle.sql','services.sql','gremory.sql','shared-rewards.sql','mining-rewards.sql')) {
    $path = Join-Path $PSScriptRoot $scriptName
    Get-Content -LiteralPath $path -Encoding UTF8 | & $MySql @options "--database=$Database"
    if ($LASTEXITCODE -ne 0) { throw "Failed in $scriptName (mysql exit $LASTEXITCODE)." }
}
Write-Output "Initialized $Database on $Server port $Port."
