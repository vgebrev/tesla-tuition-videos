#requires -Version 7.0
<#
.SYNOPSIS
    Flattens an appsettings.*.json into a Docker Compose env_file.

.DESCRIPTION
    Translates a .NET configuration file into the KEY=value form docker-compose.prod.yml
    consumes via `env_file:`. Nested keys join with a double underscore and array elements
    take a numeric index, matching how ASP.NET Core's environment-variable configuration
    provider reads them back:

        { "Cors": { "AllowedOrigins": [ "https://a", "https://b" ] } }

        Cors__AllowedOrigins__0=https://a
        Cors__AllowedOrigins__1=https://b

    The output is a *translation*, not a migration. It reproduces what the file already
    says, including the secrets — see the rotation warning the script prints at the end.

    Only the environment-specific layer needs converting. appsettings.json is baked into
    the image and is still loaded inside the container, so its values (the Serilog sink
    configuration, log levels) do not belong in the env file and are not read here.

.PARAMETER Path
    The appsettings.Production.json to read. Comments and trailing commas are accepted,
    because the .NET JSON configuration provider accepts them and the real files use them.

.PARAMETER OutFile
    Where to write. Defaults to .env.production beside this script.

.PARAMETER Exclude
    Additional key prefixes to drop, in colon form (e.g. 'SystemSettings:VideosPath').
    Added to the built-in list; see $script:DefaultExclusions.

.PARAMETER IncludeAll
    Suppress the built-in exclusions and emit every key found.

.PARAMETER Force
    Overwrite OutFile if it exists.

.EXAMPLE
    ./Convert-AppSettingsToEnv.ps1 -Path ..\TTV.Web\Api\appsettings.Production.json -OutFile .\api.env
    ./Convert-AppSettingsToEnv.ps1 -Path ..\TTV.Web\Auth\appsettings.Production.json -OutFile .\auth.env

    Two services, two source files, two env files. docker-compose.prod.yml references
    deploy/api.env and deploy/auth.env separately so that the API never holds the Google
    and Facebook client secrets and Auth never holds the Payfast passphrase.

.NOTES
    Quoting, boolean casing and the exclusion list are all load-bearing. Each is explained
    at the point it is applied.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Path,

    [string] $OutFile = (Join-Path $PSScriptRoot '.env.production'),

    [string[]] $Exclude = @(),

    [switch] $IncludeAll,

    [switch] $Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------------------------
# Keys that must NOT be carried across
# ---------------------------------------------------------------------------------------------
# Matched as prefixes against the colon-form key. Each is excluded for a different reason, so
# none of them is safe to drop from this list without checking the reason first.
$script:DefaultExclusions = [ordered]@{
    # Container-side paths. Set in docker-compose.prod.yml next to the mounts and volumes that
    # give them meaning, so the setting and the mount cannot drift apart. The Windows host paths
    # in appsettings.Production.json are meaningless inside the container.
    'SystemSettings:VideosPath'      = 'set in docker-compose.prod.yml (bind mount /srv/videos)'
    'SystemSettings:DocumentsPath'   = 'set in docker-compose.prod.yml (bind mount /srv/documents)'
    'DataProtection:KeyRingPath'     = 'set in docker-compose.prod.yml (named volume /keys)'
    'DataProtection:CertificatePath' = 'set in docker-compose.prod.yml (mounted PKCS#12)'

    # Baked into the image, including the container log path, which the Dockerfile overrides
    # with Serilog__WriteTo__file__Args__path. Re-emitting the Windows path here would send the
    # logs to a directory that does not exist on a read-only root filesystem.
    'Serilog'                        = 'baked into the image; the Dockerfile sets the log path'

    # Consumed only by SeedData, which runs solely under `/seed`. Production reads its clients,
    # scopes and resources from the auth_cfg schema in the database.
    'IdentityServerSettings'         = 'only used by /seed; production reads auth_cfg from the database'

    # The settings type was deleted with the AI tutor. Carrying it across is harmless but
    # misleading, and it used to carry a "must be a valid absolute URI even when disabled" trap.
    'SystemSettings:OllamaAiTutorSettings' = 'settings type no longer exists'

    # ASP.NET Core's own host filtering, not the Payfast AllowedHosts. Behind IIS this is already
    # handled upstream, and the default "*" is what the baked appsettings.json already provides.
    'AllowedHosts'                   = 'framework host filtering; baked appsettings.json already sets it'
    'Logging'                        = 'baked into the image; Serilog is the sink in use'
}

# Key names whose values are secrets. Used only to print a rotation checklist — the values are
# written to the env file either way, and are never echoed to the console.
$script:SecretPattern = '(?i)(password|secret|passphrase|pepper|licensekey|clientsecret|appsecret|apikey|token)'

# ---------------------------------------------------------------------------------------------
# Value rendering — must match Microsoft.Extensions.Configuration.Json exactly
# ---------------------------------------------------------------------------------------------
# The JSON configuration provider stores every leaf as JsonElement.ToString(), which renders a
# JSON boolean as bool.TrueString / bool.FalseString — "True" and "False", capitalised. That is
# not cosmetic. HostingExtensions.cs compares the raw string:
#
#     if (builder.Configuration["Authentication:Google:Enabled"] == "True")
#
# so emitting lowercase "true" here disables Google sign-in with no error anywhere: the only
# symptom is a missing button on the login page. Options binding (SystemSettings:IsTestEnvironment)
# parses case-insensitively and accepts either, so capitalised is correct for both.
function ConvertTo-ConfigurationString {
    param([System.Text.Json.JsonElement] $Element)

    switch ($Element.ValueKind) {
        ([System.Text.Json.JsonValueKind]::String) { return $Element.GetString() }
        ([System.Text.Json.JsonValueKind]::Number) { return $Element.GetRawText() }
        ([System.Text.Json.JsonValueKind]::True)   { return 'True' }
        ([System.Text.Json.JsonValueKind]::False)  { return 'False' }
        default { return $null }
    }
}

# ---------------------------------------------------------------------------------------------
# Quoting — measured against Docker Compose, not assumed
# ---------------------------------------------------------------------------------------------
# Compose interpolates env_file values. An unquoted password containing a dollar sign is
# silently truncated at the dollar: P@ss$word1 reaches the container as "P@ss", with only a
# "variable is not set" warning in the compose output to show for it.
#
# Single quotes disable interpolation entirely and are stripped on the way in, which makes them
# safe for $, ${...}, embedded double quotes, backslashes, spaces and #. Note that a doubled $$
# is NOT unescaped inside single quotes — 'a$$b' arrives as a$$b — so the value goes in verbatim.
#
# The one value single quotes cannot carry is one containing a single quote: there is no escape
# for it, and Compose fails to parse the whole file rather than just that line. Such a value is
# emitted unquoted with its dollars doubled, which covers everything except a value that both
# begins with a quote character and contains an apostrophe.
function Format-EnvFileValue {
    param([string] $Value)

    if ($Value -notmatch "'") {
        return "'$Value'"
    }

    $script:ApostropheKeys += $script:CurrentKey
    $escaped = $Value -replace '\$', '$$$$'
    if ($escaped -match "^['`"]") {
        Write-Warning "$script:CurrentKey both starts with a quote character and contains an apostrophe. Compose cannot represent this value; change it at the source."
    }
    return $escaped
}

# ---------------------------------------------------------------------------------------------
# Flatten
# ---------------------------------------------------------------------------------------------
function Expand-JsonElement {
    param(
        [System.Text.Json.JsonElement] $Element,
        [string] $Prefix = ''
    )

    switch ($Element.ValueKind) {
        ([System.Text.Json.JsonValueKind]::Object) {
            $any = $false
            foreach ($property in $Element.EnumerateObject()) {
                $any = $true
                $key = if ($Prefix) { "${Prefix}:$($property.Name)" } else { $property.Name }
                Expand-JsonElement -Element $property.Value -Prefix $key
            }
            # An empty object contributes no keys at all, the same as an empty array below.
            if (-not $any -and $Prefix) { $script:EmptyContainers += $Prefix }
        }

        ([System.Text.Json.JsonValueKind]::Array) {
            $index = 0
            foreach ($item in $Element.EnumerateArray()) {
                Expand-JsonElement -Element $item -Prefix "${Prefix}:$index"
                $index++
            }
            # Worth calling out: an empty array does not produce an empty key, it produces
            # nothing. If Cors:AllowedOrigins is [] in the source, CORS ends up unconfigured
            # rather than configured-as-empty, and the SPA's requests fail in the browser.
            if ($index -eq 0) { $script:EmptyContainers += $Prefix }
        }

        ([System.Text.Json.JsonValueKind]::Null) {
            # A JSON null is a present key with a null value, which an env var cannot express:
            # KEY= means "set to empty string", which is a different thing to Options binding.
            # Dropping it lets the type's own default apply, which is what the file meant.
            $script:NullKeys += $Prefix
        }

        default {
            $script:Flat[$Prefix] = ConvertTo-ConfigurationString -Element $Element
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------
$resolvedPath = (Resolve-Path -LiteralPath $Path).Path

if ((Test-Path -LiteralPath $OutFile) -and -not $Force) {
    throw "$OutFile already exists. Re-run with -Force to overwrite it."
}

# Parse the way the configuration provider parses: comments skipped, trailing commas allowed.
# ConvertFrom-Json is deliberately not used — it would reject the comments the real files carry.
$options = [System.Text.Json.JsonDocumentOptions]::new()
$options.CommentHandling = [System.Text.Json.JsonCommentHandling]::Skip
$options.AllowTrailingCommas = $true

$document = [System.Text.Json.JsonDocument]::Parse(
    [System.IO.File]::ReadAllText($resolvedPath), $options)

$script:Flat            = [ordered]@{}
$script:NullKeys        = @()
$script:EmptyContainers = @()
$script:ApostropheKeys  = @()

try {
    Expand-JsonElement -Element $document.RootElement
}
finally {
    $document.Dispose()
}

$exclusions = if ($IncludeAll) { @() } else { @($script:DefaultExclusions.Keys) + $Exclude }

$emitted = [ordered]@{}
$skipped = [ordered]@{}

foreach ($key in $script:Flat.Keys) {
    $match = $exclusions | Where-Object { $key -eq $_ -or $key.StartsWith("${_}:") } | Select-Object -First 1
    if ($match) {
        $reason = if ($script:DefaultExclusions.Contains($match)) { $script:DefaultExclusions[$match] } else { 'excluded by -Exclude' }
        $skipped[$key] = $reason
    }
    else {
        $emitted[$key] = $script:Flat[$key]
    }
}

$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add("# Generated by Convert-AppSettingsToEnv.ps1 on $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$lines.Add("# Source: $resolvedPath")
$lines.Add('#')
$lines.Add('# Values are single-quoted so Compose does not interpolate them. Do not remove the quotes:')
$lines.Add('# an unquoted password containing $ is silently truncated at the dollar sign.')
$lines.Add('#')
$lines.Add('# This file contains production secrets. Keep it out of source control and off backups')
$lines.Add('# that leave this host.')
$lines.Add('')

foreach ($key in $emitted.Keys) {
    $script:CurrentKey = $key
    $name = $key -replace ':', '__'
    $lines.Add("$name=$(Format-EnvFileValue -Value $emitted[$key])")
}

$directory = Split-Path -Parent $OutFile
if ($directory -and -not (Test-Path -LiteralPath $directory)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

# UTF-8 without a BOM. Compose reads the file byte-wise, and a BOM becomes part of the first
# key's name — the first setting in the file then silently fails to apply.
[System.IO.File]::WriteAllText($OutFile, ($lines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))

# ---------------------------------------------------------------------------------------------
# Restrict access — the Windows equivalent of chmod 600
# ---------------------------------------------------------------------------------------------
# A fresh ACL with inheritance disabled, granting the file's owner and SYSTEM only. Without this
# the file inherits the directory's ACL, which on a normal profile includes Users.
try {
    $acl = Get-Acl -LiteralPath $OutFile
    $acl.SetAccessRuleProtection($true, $false)
    $acl.Access | ForEach-Object { [void]$acl.RemoveAccessRule($_) }
    foreach ($identity in @([System.Security.Principal.WindowsIdentity]::GetCurrent().Name, 'NT AUTHORITY\SYSTEM')) {
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            $identity, 'FullControl', 'None', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath $OutFile -AclObject $acl
    $aclNote = 'ACL restricted to the current user and SYSTEM.'
}
catch {
    $aclNote = "Could not restrict the ACL ($($_.Exception.Message)). Set the permissions by hand."
}

# ---------------------------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------------------------
Write-Host ''
Write-Host "Wrote $($emitted.Count) settings to $OutFile" -ForegroundColor Green
Write-Host "  $aclNote"

if ($skipped.Count) {
    Write-Host ''
    Write-Host "Skipped $($skipped.Count) keys (set elsewhere, or no longer used):" -ForegroundColor Cyan
    foreach ($key in $skipped.Keys) { Write-Host ("  {0,-52} {1}" -f $key, $skipped[$key]) }
}

if ($script:EmptyContainers.Count) {
    Write-Host ''
    Write-Warning "Empty arrays/objects produce NO keys at all, not an empty value:"
    $script:EmptyContainers | ForEach-Object { Write-Host "  $_" }
    Write-Host '  If one of these is Cors:AllowedOrigins, the SPA''s requests will fail in the browser.'
}

if ($script:NullKeys.Count) {
    Write-Host ''
    Write-Warning "Null values dropped so the type's own default applies (an env var cannot express null):"
    $script:NullKeys | ForEach-Object { Write-Host "  $_" }
}

if ($script:ApostropheKeys.Count) {
    Write-Host ''
    Write-Warning "These values contain an apostrophe, so they are unquoted with dollars doubled. Check them by hand:"
    $script:ApostropheKeys | Sort-Object -Unique | ForEach-Object { Write-Host "  $_" }
}

$secrets = @($emitted.Keys | Where-Object { $_ -match $script:SecretPattern })
if ($secrets.Count) {
    Write-Host ''
    Write-Host 'Secrets carried across — rotate these at cutover, they are moving between hosts:' -ForegroundColor Yellow
    $secrets | ForEach-Object { Write-Host "  $($_ -replace ':', '__')" }
    Write-Host ''
    Write-Host '  DiscountVoucherPepper is the exception: it feeds the SHA-256 that produces voucher'
    Write-Host '  codes, so confirm the redemption path before rotating it.'
}

Write-Host ''
Write-Host 'Not in appsettings.Production.json, so check the .example files and add by hand:' -ForegroundColor Cyan
Write-Host '  ForwardedHeaders__KnownNetworks__0    the edge subnet; silent if missing'
Write-Host '  DataProtection__CertificatePassword   must match the other service'
Write-Host '  Duende__IdentityServer__LicenseKey    Auth only'
Write-Host ''
