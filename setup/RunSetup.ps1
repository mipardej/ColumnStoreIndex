<#
.SYNOPSIS
    Builds the ColumnStoreDemo database by running setup\01..05 in order.

.EXAMPLE
    .\setup\RunSetup.ps1                                  # localhost, Windows auth
    .\setup\RunSetup.ps1 -ServerInstance ".\SQL2022"
    .\setup\RunSetup.ps1 -ServerInstance "localhost,1433" -SqlLogin sa   # prompts for password

.NOTES
    Needs sqlcmd on PATH (SSMS / "Microsoft Command Line Utilities for SQL Server"
    or the new go-sqlcmd). Alternatively open the five files in SSMS and run them
    in order - they are plain T-SQL.
    Total runtime for 20M rows: ~10-20 minutes depending on the machine.
#>
param(
    [string]$ServerInstance = "localhost",
    [string]$SqlLogin
)

$ErrorActionPreference = "Stop"
$here  = Split-Path -Parent $MyInvocation.MyCommand.Path
$files = Get-ChildItem -Path $here -Filter "0*.sql" | Sort-Object Name

if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
    throw "sqlcmd not found on PATH. Install the SQL Server command line utilities or run the scripts from SSMS."
}

$auth = @("-E")
if ($SqlLogin) {
    $cred = Get-Credential -UserName $SqlLogin -Message "SQL login password"
    $auth = @("-U", $SqlLogin, "-P", $cred.GetNetworkCredential().Password)
}

foreach ($f in $files) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Write-Host ("==> {0}" -f $f.Name) -ForegroundColor Cyan
    & sqlcmd -S $ServerInstance @auth -b -C -t 0 -i $f.FullName
    if ($LASTEXITCODE -ne 0) { throw "Failed in $($f.Name) (exit code $LASTEXITCODE)." }
    Write-Host ("    done in {0:n0} s" -f $sw.Elapsed.TotalSeconds) -ForegroundColor DarkGray
}

Write-Host "ColumnStoreDemo is ready." -ForegroundColor Green
