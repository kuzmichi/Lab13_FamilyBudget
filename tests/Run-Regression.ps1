[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $BackupPath,

    [string] $PlatformPath = "${env:ProgramFiles(x86)}\1cv8t\8.3.27.1508\bin\1cv8t.exe",

    [string] $ConfigurationXml,

    [string] $OutputDirectory = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'
$backup = (Resolve-Path -LiteralPath $BackupPath).Path
$platform = (Resolve-Path -LiteralPath $PlatformPath).Path
if (-not $ConfigurationXml) {
    $ConfigurationXml = Join-Path (Split-Path -Parent $PSScriptRoot) 'FamilyBudget'
}
$config = (Resolve-Path -LiteralPath $ConfigurationXml).Path
if (-not (Test-Path -LiteralPath (Join-Path $config 'Configuration.xml') -PathType Leaf)) {
    throw "Configuration.xml was not found in $config"
}
$expected = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'v1.1.txt')).Trim()
$runDirectory = Join-Path (New-Item -Path $OutputDirectory -ItemType Directory -Force).FullName ("FamilyBudget-check-" + [guid]::NewGuid().ToString('N'))
New-Item -Path $runDirectory -ItemType Directory | Out-Null
$database = Join-Path $runDirectory 'infobase'
$testXml = Join-Path $runDirectory 'xml'

function Invoke-Platform {
    param([string] $Stage, [string[]] $Arguments)

    $log = Join-Path $runDirectory "$Stage.log"
    $process = Start-Process -FilePath $platform -WorkingDirectory $runDirectory -PassThru -Wait -ArgumentList (
        $Arguments + @('/DisableStartupMessages', '/DisableStartupDialogs', '/Out', ('"{0}"' -f $log))
    )
    if ($process.ExitCode -ne 0) {
        throw "1C stage '$Stage' exited with code $($process.ExitCode). See $log"
    }
}

$fileDatabase = '/F', ('"{0}"' -f $database)
Invoke-Platform '01-create' @('CREATEINFOBASE', ('File="{0}";Locale="ru_RU";' -f $database))
Invoke-Platform '02-restore' (@('DESIGNER') + $fileDatabase + @('/RestoreIB', ('"{0}"' -f $backup)))

Copy-Item -LiteralPath $config -Destination $testXml -Recurse
$extensionDirectory = Join-Path $testXml 'Ext'
New-Item -Path $extensionDirectory -ItemType Directory -Force | Out-Null
$startupModule = Join-Path $extensionDirectory 'ManagedApplicationModule.bsl'
if (Test-Path -LiteralPath $startupModule) {
    throw 'The XML already has a managed application module. Integrate the test startup hook into a separate test copy first.'
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'start.bsl') -Destination $startupModule

# The original test depends on the single shared module in FamilyBudget 1.1.
$module = Get-ChildItem -LiteralPath (Join-Path $testXml 'CommonModules') -Filter 'Module.bsl' -Recurse
if (@($module).Count -ne 1) {
    throw 'Expected the single FamilyBudget shared module used by tests.bsl.'
}
$testModule = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'tests.bsl'))
$sharedModule = [IO.File]::ReadAllText($module.FullName)
[IO.File]::WriteAllText($module.FullName, $sharedModule + [Environment]::NewLine + $testModule, [Text.UTF8Encoding]::new($true))
Invoke-Platform '03-update' (@('DESIGNER') + $fileDatabase + @('/LoadConfigFromFiles', ('"{0}"' -f $testXml), '/UpdateDBCfg'))

foreach ($stage in '04-run', '05-restart') {
    $resultPath = Join-Path $runDirectory "$stage.txt"
    $startupMode = 'TEST'
    if ($stage -eq '05-restart') {
        $startupMode = 'TESTVERIFY|'
    }
    Invoke-Platform $stage (@('ENTERPRISE') + $fileDatabase + @('/C', ('"{0}{1}"' -f $startupMode, $resultPath)))
    $actual = [IO.File]::ReadAllText($resultPath).Trim()
    if (($actual -replace '\r?\n', "`n") -cne ($expected -replace '\r?\n', "`n")) {
        throw "Regression output differs from v1.1.txt. See $resultPath"
    }
}

Write-Output "Both runs match v1.1.txt. Results: $runDirectory"
