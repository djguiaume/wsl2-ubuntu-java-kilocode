#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Unit tests of DevBox.psm1. Every external program is mocked: they run on Linux and Windows.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mock bodies run in the module scope; a global records what the fake commands received.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Fake test API keys.')]
param()

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path (Join-Path $repoRoot 'installer') 'DevBox.psm1') -Force
    $script:SchemaDir = Join-Path $repoRoot 'schemas'
    $script:TemplateDir = Join-Path $repoRoot 'config-templates'
    Mock -ModuleName DevBox Write-Host { }
}

Describe 'ConvertFrom-WslVersionOutput' {
    It 'parses the English output' {
        $text = @('WSL version: 2.4.4.0', 'Kernel version: 5.15.167.4-1', 'WSLg version: 1.0.65', 'Windows version: 10.0.22631.4890')
        ConvertFrom-WslVersionOutput -Text $text | Should -Be ([version]'2.4.4.0')
    }
    It 'parses localised output (<Lang>)' -ForEach @(
        @{ Lang = 'fr'; Text = @('Version de WSL : 2.5.7.0', 'Version du noyau : 6.6.87.1-1', 'Version WSLg : 1.0.66'); Expected = '2.5.7.0' }
        @{ Lang = 'de'; Text = @('WSL-Version: 2.4.13.0', 'Kernelversion: 5.15.167.4-1'); Expected = '2.4.13.0' }
        @{ Lang = 'ja'; Text = @(('WSL ' + [char]0x30D0 + [char]0x30FC + [char]0x30B8 + [char]0x30E7 + [char]0x30F3 + ': 2.6.1.0'), 'x: 6.6.87.2-1'); Expected = '2.6.1.0' }
    ) {
        ConvertFrom-WslVersionOutput -Text $Text | Should -Be ([version]$Expected)
    }
    It 'handles UTF-16 output read as bytes (NUL characters) and a BOM' {
        $raw = ([char]0xFEFF) + ('WSL version: 2.4.4.0' -replace '(.)', ('$1' + [char]0))
        ConvertFrom-WslVersionOutput -Text @($raw) | Should -Be ([version]'2.4.4.0')
    }
    It 'parses a three-part version' {
        ConvertFrom-WslVersionOutput -Text @('WSL version: 2.4.4') | Should -Be ([version]'2.4.4.0')
    }
    It 'returns $null when there is no version (inbox wsl.exe help text)' {
        ConvertFrom-WslVersionOutput -Text @('Usage: wsl.exe [Argument]', 'Options:') | Should -BeNullOrEmpty
    }
}

Describe 'Test-VersionAtLeast' {
    It '<V> >= 2.4.4 is <Ok>' -ForEach @(
        @{ V = '2.4.4.0'; Ok = $true }
        @{ V = '2.4.4'; Ok = $true }
        @{ V = '2.4.13.0'; Ok = $true }
        @{ V = '2.3.26.0'; Ok = $false }
        @{ V = '1.2.5.0'; Ok = $false }
        @{ V = '3.0.0'; Ok = $true }
    ) {
        Test-VersionAtLeast -Version ([version]$V) -Minimum ([version]'2.4.4') | Should -Be $Ok
    }
}

Describe 'ConvertFrom-WslListOutput' {
    It 'parses --quiet output and drops junk' {
        $names = @(ConvertFrom-WslListOutput -Text @('Ubuntu', ('DevBox-1.0.0' + [char]0), '', '  '))
        $names | Should -Be @('Ubuntu', 'DevBox-1.0.0')
    }
    It 'parses --verbose output, whatever the header language' {
        $rows = @(ConvertFrom-WslListOutput -Detailed -Text @('  NOM              ETAT           VERSION', '* Ubuntu           Running        2', '  DevBox-1.0.0     Stopped        2', '  Legacy           Stopped        1'))
        $rows.Count | Should -Be 3
        ($rows | Where-Object Name -EQ 'Ubuntu').IsDefault | Should -BeTrue
        ($rows | Where-Object Name -EQ 'Legacy').Version | Should -Be 1
    }
    It 'Get-WslDistribution returns nothing when wsl --list fails (no distro)' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = -1; Output = @('Windows Subsystem for Linux has no installed distributions.') } }
        @(Get-WslDistribution).Count | Should -Be 0
    }
}

Describe 'Names' {
    It 'builds a valid versioned distro name' {
        Get-VersionedDistroName -BaseName 'DevBox' -Version '1.2.0' | Should -Be 'DevBox-1.2.0'
        Get-VersionedDistroName -BaseName 'DevBox' -Version '1.2.0+build/7' | Should -Be 'DevBox-1.2.0-build-7'
        Test-DevBoxDistroName -Name (Get-VersionedDistroName -BaseName 'DevBox' -Version '1.2.0-rc.1') | Should -BeTrue
    }
    It 'rejects invalid distro names' {
        Test-DevBoxDistroName -Name 'Dev Box' | Should -BeFalse
        Test-DevBoxDistroName -Name 'a&b' | Should -BeFalse
    }
    It 'sanitises Windows user names (<In> -> <Out>)' -ForEach @(
        @{ In = 'jdoe'; Out = 'jdoe' }
        @{ In = 'DOMAIN\John.Doe'; Out = 'john-doe' }
        @{ In = 'john.doe@example.com'; Out = 'john-doe' }
        @{ In = '1234'; Out = 'u1234' }
        @{ In = 'Administrator'; Out = 'administrator' }
        @{ In = 'root'; Out = 'root-dev' }
        @{ In = ''; Out = 'dev' }
    ) {
        ConvertTo-DevBoxUserName -Name $In | Should -Be $Out
    }
    It 'strips accents' {
        ConvertTo-DevBoxUserName -Name ('J' + [char]0x00E9 + 'r' + [char]0x00F4 + 'me') | Should -Be 'jerome'
    }
    It 'reads the version from the image file name' {
        Get-BundleVersionFromFileName -FileName 'C:\b\toolbox-wsl-1.2.0.wsl' | Should -Be '1.2.0'
        Get-BundleVersionFromFileName -FileName 'toolbox-wsl-1.2.0-rc.1.wsl' | Should -Be '1.2.0-rc.1'
        Get-BundleVersionFromFileName -FileName 'other.wsl' | Should -BeNullOrEmpty
    }
    It 'parses /etc/devbox-release' {
        $h = ConvertFrom-DevBoxRelease -Text @('DEVBOX_VERSION=1.2.0', 'DEVBOX_GIT_SHA="abc"', 'junk')
        $h['DEVBOX_VERSION'] | Should -Be '1.2.0'
        $h['DEVBOX_GIT_SHA'] | Should -Be 'abc'
    }
}

Describe 'ConvertTo-CommandLineArgument' {
    It 'quotes when needed' {
        ConvertTo-CommandLineArgument -Argument 'simple' | Should -Be 'simple'
        ConvertTo-CommandLineArgument -Argument 'C:\Program Files\x' | Should -Be '"C:\Program Files\x"'
        ConvertTo-CommandLineArgument -Argument 'C:\dir with space\' | Should -Be '"C:\dir with space\\"'
        ConvertTo-CommandLineArgument -Argument 'a"b' | Should -Be '"a\"b"'
        ConvertTo-CommandLineArgument -Argument '' | Should -Be '""'
    }
}

Describe 'JSONC handling' {
    It 'removes comments and trailing commas but keeps strings intact' {
        $text = @'
{
  // line comment
  "url": "https://host/path//x", /* block
  comment */ "glob": "/* not a comment */",
  "list": [1, 2, ],
  "quote": "a \" // b",
}
'@
        $o = ConvertFrom-DevBoxJson -Text $text
        $o.url | Should -Be 'https://host/path//x'
        $o.glob | Should -Be '/* not a comment */'
        @($o.list).Count | Should -Be 2
        $o.quote | Should -Be 'a " // b'
    }
    It 'keeps ISO dates as strings' {
        $o = ConvertFrom-DevBoxJson -Text '{"d": "2024-01-02T03:04:05Z"}'
        Get-JsonTypeName -Value $o.d | Should -Be 'string'
    }
    It 'throws on invalid JSON' {
        { ConvertFrom-DevBoxJson -Text '{"a": }' } | Should -Throw
    }
}

Describe 'Test-JsonSchema' {
    BeforeAll {
        $script:schema = ConvertFrom-DevBoxJson -Text @'
{
  "type": "object",
  "required": ["name", "mode"],
  "additionalProperties": false,
  "properties": {
    "name": { "type": "string", "pattern": "^[a-z]+$", "minLength": 2 },
    "mode": { "enum": ["a", "b"] },
    "count": { "type": "integer", "minimum": 1, "maximum": 5 },
    "ratio": { "type": "number" },
    "flag": { "type": "boolean" },
    "opt": { "type": ["string", "null"] },
    "tags": { "type": "array", "items": { "type": "string" }, "minItems": 1 },
    "servers": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["url"],
        "properties": { "url": { "type": "string", "pattern": "^https://" } }
      }
    },
    "env": { "type": "object", "additionalProperties": { "type": "string" } }
  }
}
'@
    }
    It 'accepts a valid document' {
        $doc = ConvertFrom-DevBoxJson -Text '{"name":"abc","mode":"a","count":3,"ratio":0.5,"flag":true,"opt":null,"tags":["x"],"servers":[{"url":"https://x"}],"env":{"A":"1"}}'
        @(Test-JsonSchema -Instance $doc -Schema $schema).Count | Should -Be 0
    }
    It 'reports <Case>' -ForEach @(
        @{ Case = 'missing required'; Json = '{"name":"abc"}'; Expect = 'missing required property "mode"' }
        @{ Case = 'wrong type'; Json = '{"name":1,"mode":"a"}'; Expect = '$.name: expected string, found integer' }
        @{ Case = 'pattern'; Json = '{"name":"ABC","mode":"a"}'; Expect = 'does not match pattern' }
        @{ Case = 'minLength'; Json = '{"name":"a","mode":"a"}'; Expect = 'shorter than 2' }
        @{ Case = 'enum'; Json = '{"name":"abc","mode":"c"}'; Expect = 'is not one of' }
        @{ Case = 'additionalProperties false'; Json = '{"name":"abc","mode":"a","zzz":1}'; Expect = 'unknown property "zzz"' }
        @{ Case = 'integer vs number'; Json = '{"name":"abc","mode":"a","count":1.5}'; Expect = '$.count: expected integer' }
        @{ Case = 'maximum'; Json = '{"name":"abc","mode":"a","count":9}'; Expect = 'above maximum' }
        @{ Case = 'items'; Json = '{"name":"abc","mode":"a","tags":["x",2]}'; Expect = '$.tags[1]: expected string' }
        @{ Case = 'minItems'; Json = '{"name":"abc","mode":"a","tags":[]}'; Expect = 'fewer than 1 items' }
        @{ Case = 'nested object in array'; Json = '{"name":"abc","mode":"a","servers":[{"url":"http://x"}]}'; Expect = '$.servers[0].url' }
        @{ Case = 'additionalProperties schema'; Json = '{"name":"abc","mode":"a","env":{"A":1}}'; Expect = '$.env.A: expected string' }
        @{ Case = 'boolean type'; Json = '{"name":"abc","mode":"a","flag":"true"}'; Expect = '$.flag: expected boolean' }
        @{ Case = 'root type'; Json = '[1]'; Expect = '$: expected object' }
    ) {
        $doc = ConvertFrom-DevBoxJson -Text $Json
        $errors = @(Test-JsonSchema -Instance $doc -Schema $schema)
        $errors.Count | Should -BeGreaterThan 0
        ($errors -join "`n") | Should -BeLike ('*' + [WildcardPattern]::Escape($Expect) + '*')
    }
    It 'validates the shipped devbox.json template against devbox.schema.json' {
        $doc = Read-DevBoxJsonFile -Path (Join-Path $TemplateDir 'devbox.json')
        $schema2 = Read-DevBoxJsonFile -Path (Join-Path $SchemaDir 'devbox.schema.json')
        @(Test-JsonSchema -Instance $doc -Schema $schema2) | Should -BeNullOrEmpty
    }
    It 'rejects guiApplications=true and a bad distro name in devbox.json' {
        $doc = Read-DevBoxJsonFile -Path (Join-Path $TemplateDir 'devbox.json')
        $doc.wslconfig.guiApplications = $true
        $doc.distro.name = 'Dev Box'
        $schema2 = Read-DevBoxJsonFile -Path (Join-Path $SchemaDir 'devbox.schema.json')
        @(Test-JsonSchema -Instance $doc -Schema $schema2).Count | Should -Be 2
    }
}

Describe 'Test-DevBoxConfigFolder' {
    BeforeEach {
        $script:cfg = Join-Path $TestDrive ('cfg' + [guid]::NewGuid().ToString('N'))
        $script:sch = Join-Path $TestDrive ('sch' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $cfg 'kilo') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $cfg 'maven') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $cfg 'certs') -Force | Out-Null
        New-Item -ItemType Directory -Path $sch -Force | Out-Null
        Copy-Item (Join-Path $TemplateDir 'devbox.json') (Join-Path $cfg 'devbox.json')
        Copy-Item (Join-Path $SchemaDir 'devbox.schema.json') (Join-Path $sch 'devbox.schema.json')
        Set-Content -Path (Join-Path $cfg 'kilo/kilo.jsonc') -Value "{ // comment`n `"model`": `"x`", }"
        Set-Content -Path (Join-Path $cfg 'maven/settings.xml') -Value '<settings><mirrors/></settings>'
        Set-Content -Path (Join-Path $cfg 'certs/ca.crt') -Value "-----BEGIN CERTIFICATE-----`nAAAA`n-----END CERTIFICATE-----"
    }
    It 'accepts a valid folder and warns when kilo.schema.json is missing' {
        $r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch)
        @($r | Where-Object Status -EQ 'Error').Count | Should -Be 0
        ($r | Where-Object File -EQ 'kilo/kilo.jsonc').Status | Should -Be 'Warn'
        ($r | Where-Object File -Like '*settings.xml').Status | Should -Be 'Ok'
    }
    It 'validates kilo.jsonc when its schema exists' {
        Set-Content -Path (Join-Path $sch 'kilo.schema.json') -Value '{"type":"object","required":["provider"]}'
        $r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch)
        ($r | Where-Object File -EQ 'kilo/kilo.jsonc').Status | Should -Be 'Error'
    }
    It 'fails on malformed Maven XML, DTDs and a wrong root element' {
        Set-Content -Path (Join-Path $cfg 'maven/settings.xml') -Value '<settings><mirrors></settings>'
        (@(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch) | Where-Object File -Like '*settings.xml').Status | Should -Be 'Error'
        Set-Content -Path (Join-Path $cfg 'maven/settings.xml') -Value '<!DOCTYPE x [<!ENTITY e "x">]><settings>&e;</settings>'
        (@(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch) | Where-Object File -Like '*settings.xml').Status | Should -Be 'Error'
        Set-Content -Path (Join-Path $cfg 'maven/settings.xml') -Value '<project/>'
        (@(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch) | Where-Object File -Like '*settings.xml').Detail | Should -BeLike '*expected <settings>*'
    }
    It 'fails on an invalid devbox.json and a non-PEM certificate' {
        Set-Content -Path (Join-Path $cfg 'devbox.json') -Value '{"distro": {}}'
        Set-Content -Path (Join-Path $cfg 'certs/ca.crt') -Value 'binary'
        $r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch)
        ($r | Where-Object File -EQ 'devbox.json').Status | Should -Be 'Error'
        ($r | Where-Object File -EQ 'certs/ca.crt').Status | Should -Be 'Error'
    }
    It 'fails when devbox.json is missing' {
        Remove-Item (Join-Path $cfg 'devbox.json')
        ($r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $sch)) | Out-Null
        ($r | Where-Object File -EQ 'devbox.json').Status | Should -Be 'Error'
    }
}

Describe 'Test-DevBoxNpmrc' {
    BeforeAll {
        function script:Test-Npmrc {
            param([string[]]$Line)
            $f = Join-Path $TestDrive ('npmrc-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($f, (($Line -join "`n") + "`n"))
            return @(Test-DevBoxNpmrc -Path $f)
        }
    }
    It 'accepts the shipped config-templates/npm/npmrc' {
        @(Test-DevBoxNpmrc -Path (Join-Path (Join-Path $TemplateDir 'npm') 'npmrc')) | Should -BeNullOrEmpty
    }
    It 'accepts a valid file with comments, spaces around =, scoped registries and ${ENV_VAR} secrets' {
        $r = @(Test-Npmrc -Line @(
            '# comment', '  ; other comment', '',
            'registry = https://nexus.example.internal/repository/npm-proxy/',
            '@corp:registry=https://artifactory.example.internal/artifactory/api/npm/npm-remote/',
            'cafile=/etc/ssl/certs/ca-certificates.crt',
            'strict-ssl=true',
            '//nexus.example.internal/repository/npm-proxy/:_authToken=${NPM_TOKEN}',
            '//artifactory.example.internal/:_auth = ${NPM_AUTH}',
            '//artifactory.example.internal/:_password=${NPM_PASSWORD}',
            'password=${_PW1}',
            'prefix=${HOME}/.local'
        ))
        $r | Should -BeNullOrEmpty
    }
    It 'accepts CRLF line endings and a UTF-8 BOM' {
        $f = Join-Path $TestDrive 'npmrc-crlf'
        [System.IO.File]::WriteAllText($f, ([char]0xFEFF + "registry=https://r.example.internal/`r`n//r.example.internal/:_authToken=`${NPM_TOKEN}`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        @(Test-DevBoxNpmrc -Path $f) | Should -BeNullOrEmpty
    }
    It 'reports <Case>' -ForEach @(
        @{ Case = 'a line without ='; Line = @('# ok', 'registry'); Expect = 'npm/npmrc line 2: expected key=value*' }
        @{ Case = 'an empty key'; Line = @('=value'); Expect = 'npm/npmrc line 1: expected key=value*' }
        @{ Case = 'a key with a space'; Line = @('my key=value'); Expect = 'npm/npmrc line 1: expected key=value*' }
        @{ Case = 'an http registry'; Line = @('registry=http://nexus.example.internal/'); Expect = 'npm/npmrc line 1: registry must be an https:// URL' }
        @{ Case = 'an http scoped registry'; Line = @('', '@corp:registry=http://nexus.example.internal/'); Expect = 'npm/npmrc line 2: @corp:registry must be an https:// URL' }
        @{ Case = 'an empty registry'; Line = @('registry='); Expect = 'npm/npmrc line 1: registry must be an https:// URL' }
        @{ Case = 'a relative cafile'; Line = @('cafile=certs/ca.crt'); Expect = 'npm/npmrc line 1: cafile must be an absolute Linux path*' }
        @{ Case = 'a Windows cafile'; Line = @('cafile=C:\certs\ca.crt'); Expect = 'npm/npmrc line 1: cafile must be an absolute Linux path*' }
        @{ Case = 'strict-ssl=false'; Line = @('strict-ssl = false'); Expect = 'npm/npmrc line 1: strict-ssl=false is not allowed*' }
        @{ Case = 'a literal _authToken'; Line = @('registry=https://r.example.internal/', '//r.example.internal/:_authToken=abc123'); Expect = 'literal secret in npm/npmrc line 2: use ${ENV_VAR} or npm login' }
        @{ Case = 'a literal _auth'; Line = @('_auth=literal-value'); Expect = 'literal secret in npm/npmrc line 1: use ${ENV_VAR} or npm login' }
        @{ Case = 'a literal _password'; Line = @('//r.example.internal/:_password=literal-value'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'a literal password'; Line = @('password=secret'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'a token mixing text and a reference'; Line = @('//r.example.internal/:_authToken=x${NPM_TOKEN}'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'two references'; Line = @('//r.example.internal/:_authToken=${A}${B}'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'an invalid variable name'; Line = @('//r.example.internal/:_authToken=${1TOKEN}'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'a $VAR reference without braces'; Line = @('//r.example.internal/:_authToken=$NPM_TOKEN'); Expect = 'literal secret in npm/npmrc line 1: *' }
        @{ Case = 'an empty token'; Line = @('//r.example.internal/:_authToken='); Expect = 'literal secret in npm/npmrc line 1: *' }
    ) {
        $r = @(Test-Npmrc -Line $Line)
        $r.Count | Should -Be 1
        $r[0] | Should -BeLike $Expect.Replace('[', '`[').Replace(']', '`]')
    }
    It 'never copies a secret value into the messages' {
        $r = @(Test-Npmrc -Line @('//r.example.internal/:_authToken=s3cr3t-value'))
        ($r -join ' ') | Should -Not -BeLike '*s3cr3t-value*'
    }
    It 'reports every error with its line number' {
        $r = @(Test-Npmrc -Line @('registry=http://a/', 'strict-ssl=false', 'bad line', 'password=x'))
        $r.Count | Should -Be 4
        $r[0] | Should -BeLike '*line 1:*'
        $r[1] | Should -BeLike '*line 2:*'
        $r[2] | Should -BeLike '*line 3:*'
        $r[3] | Should -BeLike '*line 4:*'
    }
    It 'refuses a file larger than 64 KiB' {
        $f = Join-Path $TestDrive 'npmrc-big'
        [System.IO.File]::WriteAllText($f, ('# ' + ('x' * 65536) + "`n"))
        $r = @(Test-DevBoxNpmrc -Path $f)
        $r.Count | Should -Be 1
        $r[0] | Should -BeLike '*larger than 64 KiB*'
    }
    It 'refuses a file that is not UTF-8 text' {
        $f = Join-Path $TestDrive 'npmrc-latin1'
        [System.IO.File]::WriteAllBytes($f, [byte[]](0x23, 0x20, 0xE9, 0x0A))
        @(Test-DevBoxNpmrc -Path $f)[0] | Should -BeLike '*not valid UTF-8*'
        [System.IO.File]::WriteAllBytes($f, [byte[]](0x61, 0x3D, 0x00, 0x0A))
        @(Test-DevBoxNpmrc -Path $f)[0] | Should -BeLike '*not a text file*'
    }
    It 'is checked by Test-DevBoxConfigFolder' {
        $cfg = Join-Path $TestDrive ('cfgnpm' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $cfg 'npm') -Force | Out-Null
        Copy-Item (Join-Path $TemplateDir 'devbox.json') (Join-Path $cfg 'devbox.json')
        Copy-Item (Join-Path (Join-Path $TemplateDir 'npm') 'npmrc') (Join-Path $cfg 'npm/npmrc')
        $r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $SchemaDir)
        ($r | Where-Object File -EQ 'npm/npmrc').Status | Should -Be 'Ok'
        Add-Content -Path (Join-Path $cfg 'npm/npmrc') -Value 'strict-ssl=false'
        $r = @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $SchemaDir)
        ($r | Where-Object File -EQ 'npm/npmrc').Status | Should -Be 'Error'
        ($r | Where-Object File -EQ 'npm/npmrc').Detail | Should -BeLike '*strict-ssl=false*'
    }
    It 'is optional: no result when config/npm/npmrc is absent' {
        $cfg = Join-Path $TestDrive ('cfgnonpm' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $cfg -Force | Out-Null
        Copy-Item (Join-Path $TemplateDir 'devbox.json') (Join-Path $cfg 'devbox.json')
        @(Test-DevBoxConfigFolder -ConfigDir $cfg -SchemaDir $SchemaDir | Where-Object File -EQ 'npm/npmrc').Count | Should -Be 0
    }
}

Describe 'SHA256SUMS check' {
    BeforeEach {
        $script:b = Join-Path $TestDrive ('b' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $b 'schemas') -Force | Out-Null
        $script:wsl = Join-Path $b 'toolbox-wsl-1.2.0.wsl'
        [System.IO.File]::WriteAllBytes($wsl, [byte[]](0..255))
        Set-Content -Path (Join-Path $b 'schemas/devbox.schema.json') -Value '{}'
        Set-Content -Path (Join-Path $b 'Install-DevBox.ps1') -Value '# x'
        $script:h = { param($p) (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    It 'parses both SHA256SUMS formats' {
        $s = ConvertFrom-Sha256Sum -Text @((('a' * 64) + '  ./x.wsl'), (('B' * 64) + ' *dir/y'), 'garbage')
        $s['x.wsl'] | Should -Be ('a' * 64)
        $s['dir/y'] | Should -Be ('b' * 64)
        $s.Count | Should -Be 2
    }
    It 'passes when the hashes match' {
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value @(
            ((& $h $wsl) + '  toolbox-wsl-1.2.0.wsl'),
            ((& $h (Join-Path $b 'schemas/devbox.schema.json')) + '  schemas/devbox.schema.json'),
            (('0' * 64) + '  config/devbox.json'))
        $r = @(Test-BundleHash -BundleDir $b -WslFile $wsl)
        @($r | Where-Object Status -NE 'Ok').Count | Should -Be 0
        @($r | Where-Object File -Like 'config/*').Count | Should -Be 0
    }
    It 'fails when the image was modified' {
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value ((& $h $wsl) + '  toolbox-wsl-1.2.0.wsl')
        [System.IO.File]::WriteAllBytes($wsl, [byte[]](1..255))
        (@(Test-BundleHash -BundleDir $b -WslFile $wsl) | Where-Object File -EQ 'toolbox-wsl-1.2.0.wsl').Status | Should -Be 'Error'
    }
    It 'fails when the image is not listed or SHA256SUMS is missing' {
        @(Test-BundleHash -BundleDir $b -WslFile $wsl)[0].Status | Should -Be 'Error'
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value (('0' * 64) + '  other.wsl')
        @(Test-BundleHash -BundleDir $b -WslFile $wsl | Where-Object Detail -Like '*not listed*').Count | Should -Be 1
    }
    It 'only warns for a re-signed script' {
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value @(((& $h $wsl) + '  toolbox-wsl-1.2.0.wsl'), (('0' * 64) + '  Install-DevBox.ps1'))
        (@(Test-BundleHash -BundleDir $b -WslFile $wsl) | Where-Object File -EQ 'Install-DevBox.ps1').Status | Should -Be 'Warn'
    }
}

Describe 'Test-BundleSignature' {
    BeforeEach {
        $script:b = Join-Path $TestDrive ('s' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $b -Force | Out-Null
        $script:wsl = Join-Path $b 'toolbox-wsl-1.2.0.wsl'
        Set-Content -Path $wsl -Value 'x'
        Set-Content -Path ($wsl + '.sigstore.json') -Value '{}'
    }
    It 'warns without cosign and fails with -RequireSignature' {
        Mock -ModuleName DevBox Find-CosignExe { $null }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Warn'
        (Test-BundleSignature -BundleDir $b -WslFile $wsl -RequireSignature).Status | Should -Be 'Error'
    }
    It 'calls cosign verify-blob with the bundle and identity' {
        Mock -ModuleName DevBox Find-CosignExe { 'C:\b\cosign.exe' }
        Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 0; Output = @('Verified OK') } }
        $v = [pscustomobject]@{ certificateIdentityRegexp = '^id$'; offline = $true; trustedRoot = 'trusted_root.json' }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v).Status | Should -Be 'Ok'
        Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 1 -ParameterFilter {
            $a = $ArgumentList -join ' '
            $a -like 'verify-blob --bundle *toolbox-wsl-1.2.0.wsl.sigstore.json --certificate-identity-regexp ^id$ --certificate-oidc-issuer https://token.actions.githubusercontent.com --trusted-root *trusted_root.json --offline *toolbox-wsl-1.2.0.wsl'
        }
    }
    It 'fails when cosign rejects the signature, even without -RequireSignature' {
        Mock -ModuleName DevBox Find-CosignExe { 'cosign' }
        Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 1; Output = @('error: none of the expected identities matched') } }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Error'
    }
}

Describe '.wslconfig merge' {
    BeforeAll {
        $script:settings = [ordered]@{ networkingMode = 'mirrored'; dnsTunneling = $true; autoProxy = $true; guiApplications = $false }
    }
    It 'creates the [wsl2] section in an empty file' {
        $m = Merge-WslConfigContent -Content '' -Settings $settings
        $m.Content | Should -Be ("[wsl2]`r`nnetworkingMode=mirrored`r`ndnsTunneling=true`r`nautoProxy=true`r`nguiApplications=false`r`n")
        @($m.Changes | Where-Object Action -EQ 'Added').Count | Should -Be 4
    }
    It 'keeps other keys, sections and comments and changes values in place' {
        $in = "# global settings`r`n[wsl2]`r`nmemory=8GB # half`r`nNetworkingMode = nat ; old`r`nguiApplications=true`r`n`r`n[experimental]`r`nsparseVhd=true`r`n"
        $m = Merge-WslConfigContent -Content $in -Settings $settings
        $expected = "# global settings`r`n[wsl2]`r`nmemory=8GB # half`r`nNetworkingMode = mirrored ; old`r`nguiApplications=false`r`ndnsTunneling=true`r`nautoProxy=true`r`n`r`n[experimental]`r`nsparseVhd=true`r`n"
        $m.Content | Should -Be $expected
        $changed = @($m.Changes | Where-Object Action -EQ 'Changed')
        $changed.Count | Should -Be 2
        ($changed | Where-Object Key -EQ 'networkingMode').OldValue | Should -Be 'nat'
    }
    It 'appends a [wsl2] section after other sections and keeps LF line endings' {
        $m = Merge-WslConfigContent -Content "[experimental]`nautoMemoryReclaim=gradual`n" -Settings ([ordered]@{ dnsTunneling = $true })
        $m.Content | Should -Be "[experimental]`nautoMemoryReclaim=gradual`n`n[wsl2]`ndnsTunneling=true`n"
    }
    It 'reports Unchanged when values already match (case-insensitive booleans)' {
        $m = Merge-WslConfigContent -Content "[wsl2]`r`ndnsTunneling=True`r`n" -Settings ([ordered]@{ dnsTunneling = $true })
        $m.Changes[0].Action | Should -Be 'Unchanged'
        $m.Content | Should -Be "[wsl2]`r`ndnsTunneling=True`r`n"
    }
    It 'does not touch the same key in another section' {
        $m = Merge-WslConfigContent -Content "[other]`r`ndnsTunneling=false`r`n[wsl2]`r`n" -Settings ([ordered]@{ dnsTunneling = $true })
        $m.Content | Should -Be "[other]`r`ndnsTunneling=false`r`n[wsl2]`r`ndnsTunneling=true`r`n"
    }
    Context 'Set-WslConfig' {
        BeforeEach {
            $script:path = Join-Path $TestDrive ('wslconfig' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($path, "[wsl2]`r`nnetworkingMode=nat`r`nmemory=4GB`r`n")
            $null = Initialize-DevBoxLog -Directory $TestDrive
        }
        It 'writes a timestamped backup and warns for each changed value' {
            Set-WslConfig -Path $path -Settings $settings -Timestamp '20250101-000000' | Should -BeTrue
            Test-Path ($path + '.devbox-20250101-000000.bak') | Should -BeTrue
            [System.IO.File]::ReadAllText($path + '.devbox-20250101-000000.bak') | Should -Be "[wsl2]`r`nnetworkingMode=nat`r`nmemory=4GB`r`n"
            [System.IO.File]::ReadAllText($path) | Should -BeLike '*networkingMode=mirrored*memory=4GB*'
            @(Get-DevBoxResult | Where-Object { $_.Status -eq 'Warn' -and $_.Detail -like '*networkingMode changed from nat to mirrored*' }).Count | Should -Be 1
        }
        It 'changes nothing with -WhatIf' {
            Set-WslConfig -Path $path -Settings $settings -WhatIf | Should -BeFalse
            [System.IO.File]::ReadAllText($path) | Should -Be "[wsl2]`r`nnetworkingMode=nat`r`nmemory=4GB`r`n"
            @(Get-ChildItem -Path ($path + '.devbox-*')).Count | Should -Be 0
        }
        It 'does nothing when already up to date' {
            Set-WslConfig -Path $path -Settings $settings | Should -BeTrue
            Set-WslConfig -Path $path -Settings $settings | Should -BeFalse
        }
    }
}

Describe 'Test-DevBoxPrerequisite' {
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Test-DevBoxIsWindows { $true }
        Mock -ModuleName DevBox Test-DevBoxIsElevated { $false }
        Mock -ModuleName DevBox Get-DevBoxWindowsBuild { 22631 }
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { @{} }
        Mock -ModuleName DevBox Test-DevBoxWslExePresent { $true }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('WSL version: 2.4.4.0') } } -ParameterFilter { $ArgumentList[0] -eq '--version' }
        Mock -ModuleName DevBox Get-DevBoxLxssDefaultVersion { 2 }
        Mock -ModuleName DevBox Get-DevBoxHypervisorInfo { [pscustomobject]@{ HypervisorPresent = $true; FirmwareEnabled = $false } }
        Mock -ModuleName DevBox Get-DevBoxScriptSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'CN=IT'; ExecutionPolicy = 'AllSigned' } }
    }
    It 'passes on a ready machine' {
        Test-DevBoxPrerequisite -ScriptPath 'x.ps1' | Should -BeTrue
    }
    It 'fails with an IT message on <Case>' -ForEach @(
        @{ Case = 'old Windows'; Setup = { Mock -ModuleName DevBox Get-DevBoxWindowsBuild { 18363 } }; Expect = '*build 18363 is too old*' }
        @{ Case = 'old WSL'; Setup = { Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('WSL version: 2.3.26.0') } } -ParameterFilter { $ArgumentList[0] -eq '--version' } }; Expect = '*older than 2.4.4*' }
        @{ Case = 'inbox WSL'; Setup = { Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = -1; Output = @('Usage: wsl.exe') } } -ParameterFilter { $ArgumentList[0] -eq '--version' } }; Expect = '*legacy inbox WSL*' }
        @{ Case = 'no wsl.exe'; Setup = { Mock -ModuleName DevBox Test-DevBoxWslExePresent { $false } }; Expect = '*Ask your IT support*' }
        @{ Case = 'policy'; Setup = { Mock -ModuleName DevBox Get-DevBoxWslPolicy { @{ AllowWSL = 0 } } }; Expect = '*group policy*' }
        @{ Case = 'WSL 1 default'; Setup = { Mock -ModuleName DevBox Get-DevBoxLxssDefaultVersion { 1 } }; Expect = '*set-default-version 2*' }
        @{ Case = 'no VT-x'; Setup = { Mock -ModuleName DevBox Get-DevBoxHypervisorInfo { [pscustomobject]@{ HypervisorPresent = $false; FirmwareEnabled = $false } } }; Expect = '*BIOS/UEFI*' }
        @{ Case = 'no VMP'; Setup = { Mock -ModuleName DevBox Get-DevBoxHypervisorInfo { [pscustomobject]@{ HypervisorPresent = $false; FirmwareEnabled = $true } } }; Expect = '*Virtual Machine Platform*' }
        @{ Case = 'tampered script'; Setup = { Mock -ModuleName DevBox Get-DevBoxScriptSignature { [pscustomobject]@{ Status = 'HashMismatch'; Signer = ''; ExecutionPolicy = 'AllSigned' } } }; Expect = '*modified after signing*' }
    ) {
        . $Setup
        Test-DevBoxPrerequisite -ScriptPath 'x.ps1' | Should -BeFalse
        (@(Get-DevBoxResult | Where-Object Status -EQ 'Error') | ForEach-Object { $_.Detail }) -join "`n" | Should -BeLike $Expect
    }
    It 'only warns for an unsigned script and for elevation' {
        Mock -ModuleName DevBox Get-DevBoxScriptSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = ''; ExecutionPolicy = 'RemoteSigned' } }
        Mock -ModuleName DevBox Test-DevBoxIsElevated { $true }
        Test-DevBoxPrerequisite -ScriptPath 'x.ps1' | Should -BeTrue
        @(Get-DevBoxResult | Where-Object Status -EQ 'Warn').Count | Should -Be 2
    }
    It 'never calls anything that needs elevation' {
        $null = Test-DevBoxPrerequisite -ScriptPath 'x.ps1'
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 0 -ParameterFilter { $ArgumentList[0] -ne '--version' }
    }
}

Describe 'Install or upgrade decision' {
    BeforeAll {
        $script:s = Resolve-DevBoxSetting -Config (ConvertFrom-DevBoxJson -Text '{"distro":{"name":"DevBox"}}') -BundleVersion '1.2.0'
    }
    It 'uses a versioned name by default' {
        $s.Name | Should -Be 'DevBox-1.2.0'
        $s.Location | Should -BeLike '*DevBox-1.2.0'
    }
    It 'installs when nothing is registered' {
        $p = Get-DevBoxInstallPlan -Settings $s -Existing @('Ubuntu') -BundleVersion '1.2.0'
        $p.Mode | Should -Be 'Install'
        $p.Name | Should -Be 'DevBox-1.2.0'
    }
    It 'upgrades side by side from the newest older version' {
        $p = Get-DevBoxInstallPlan -Settings $s -Existing @('DevBox-1.0.0', 'DevBox-1.10.0', 'DevBox-1.9.0', 'DevBoxOther') -BundleVersion '1.2.0'
        $p.Mode | Should -Be 'Upgrade'
        $p.Name | Should -Be 'DevBox-1.2.0'
        $p.From | Should -Be 'DevBox-1.10.0'
    }
    It 'reconfigures when the same version is installed' {
        $p = Get-DevBoxInstallPlan -Settings $s -Existing @('DevBox-1.2.0') -BundleVersion '1.2.0' -GetVersion { param($n) $null = $n; '1.2.0' }
        $p.Mode | Should -Be 'Reconfigure'
    }
    It 'upgrades an unversioned install with the same name to a versioned name' {
        $s2 = Resolve-DevBoxSetting -Config $null -DistroName 'DevBox' -BundleVersion '1.2.0'
        $s2.Name | Should -Be 'DevBox'
        $p = Get-DevBoxInstallPlan -Settings $s2 -Existing @('DevBox') -BundleVersion '1.2.0' -GetVersion { param($n) $null = $n; '1.0.0' }
        $p.Mode | Should -Be 'Upgrade'
        $p.Name | Should -Be 'DevBox-1.2.0'
        $p.From | Should -Be 'DevBox'
    }
}

Describe 'Install-DevBoxDistro' {
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        $script:loc = Join-Path $TestDrive ('loc' + [guid]::NewGuid().ToString('N'))
    }
    It 'uses wsl --install --from-file with name and location' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @() } }
        Install-DevBoxDistro -Name 'DevBox-1.2.0' -Location $loc -WslFile 'C:\b\toolbox-wsl-1.2.0.wsl' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join '|') -eq ('--install|--from-file|C:\b\toolbox-wsl-1.2.0.wsl|--name|DevBox-1.2.0|--location|' + $loc + '|--no-launch')
        }
    }
    It 'falls back to wsl --import --version 2' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 1; Output = @('Invalid command line argument: --from-file') } } -ParameterFilter { $ArgumentList[0] -eq '--install' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @() } } -ParameterFilter { $ArgumentList[0] -eq '--import' }
        Install-DevBoxDistro -Name 'DevBox-1.2.0' -Location $loc -WslFile 'x.wsl' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join '|') -eq ('--import|DevBox-1.2.0|' + $loc + '|x.wsl|--version|2')
        }
    }
    It 'refuses a non-empty install folder' {
        New-Item -ItemType Directory -Path $loc | Out-Null
        Set-Content -Path (Join-Path $loc 'ext4.vhdx') -Value 'x'
        Mock -ModuleName DevBox Invoke-WslExe { throw 'should not be called' }
        { Install-DevBoxDistro -Name 'DevBox-1.2.0' -Location $loc -WslFile 'x.wsl' } | Should -Throw '*not empty*'
    }
    It 'does nothing with -WhatIf' {
        Mock -ModuleName DevBox Invoke-WslExe { throw 'should not be called' }
        Install-DevBoxDistro -Name 'DevBox-1.2.0' -Location $loc -WslFile 'x.wsl' -WhatIf | Should -BeFalse
        Test-Path $loc | Should -BeFalse
    }
}

Describe 'Config, secret and user' {
    BeforeEach { $null = Initialize-DevBoxLog -Directory $TestDrive }
    It 'packs config/ and ide/ with tar.exe and streams the tar to devbox apply-config as root' {
        $cfg = Join-Path $TestDrive 'bundle/config'
        New-Item -ItemType Directory -Path $cfg -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'bundle/ide') -Force | Out-Null
        Mock -ModuleName DevBox Invoke-TarExe { 0 }
        Mock -ModuleName DevBox Invoke-WslWithInput { 0 }
        Invoke-DevBoxApplyConfig -Name 'DevBox-1.2.0' -ConfigDir $cfg -IdeDir (Join-Path $TestDrive 'bundle/ide') | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-TarExe -Times 1 -ParameterFilter {
            $a = $ArgumentList -join '|'
            $a -like '-c|-f|*.tar|--format|ustar|-C|*bundle|config|-C|*bundle|ide'
        }
        Should -Invoke -ModuleName DevBox Invoke-WslWithInput -Times 1 -ParameterFilter {
            ($ArgumentList -join ' ') -eq '-d DevBox-1.2.0 -u root -- devbox apply-config' -and $InputFile -like '*.tar'
        }
    }
    It 'renames a config folder with another name to config/ inside the tar' {
        $cfg = Join-Path $TestDrive 'my-config'
        New-Item -ItemType Directory -Path $cfg -Force | Out-Null
        Mock -ModuleName DevBox Invoke-TarExe { 0 }
        Mock -ModuleName DevBox Invoke-WslWithInput { 0 }
        $null = Invoke-DevBoxApplyConfig -Name 'D' -ConfigDir $cfg
        Should -Invoke -ModuleName DevBox Invoke-TarExe -Times 1 -ParameterFilter { ($ArgumentList -join '|') -like '*|-s|#^my-config#config#|-C|*|my-config' }
    }
    It 'passes the secret on stdin only, never on the command line' {
        Mock -ModuleName DevBox Invoke-WslWithInput { $global:DevBoxTestStdin = [System.Text.Encoding]::UTF8.GetString($InputBytes); 0 }
        $sec = ConvertTo-SecureString -String 'sk-test-123' -AsPlainText -Force
        Set-DevBoxSecret -Name 'DevBox-1.2.0' -SecretName 'llm-api-key' -Value $sec | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslWithInput -Times 1 -ParameterFilter {
            ($ArgumentList -join ' ') -eq '-d DevBox-1.2.0 -u root -- devbox set-secret llm-api-key' -and $null -eq $InputFile
        }
        $global:DevBoxTestStdin | Should -Be 'sk-test-123'
        Remove-Variable -Name DevBoxTestStdin -Scope Global
    }
    It 'takes the API key from the environment, then from the prompt' {
        $env:DEVBOX_TEST_KEY = 'from-env'
        try {
            $k = Get-DevBoxApiKey -EnvVar 'DEVBOX_TEST_KEY'
            [System.Text.Encoding]::UTF8.GetString((ConvertFrom-DevBoxSecureString -Secure $k)) | Should -Be 'from-env'
        }
        finally { Remove-Item Env:\DEVBOX_TEST_KEY }
        Mock -ModuleName DevBox Test-DevBoxInteractive { $true }
        Mock -ModuleName DevBox Read-DevBoxSecret { ConvertTo-SecureString -String 'typed' -AsPlainText -Force }
        $k2 = Get-DevBoxApiKey -EnvVar 'DEVBOX_TEST_KEY_UNSET'
        [System.Text.Encoding]::UTF8.GetString((ConvertFrom-DevBoxSecureString -Secure $k2)) | Should -Be 'typed'
        Mock -ModuleName DevBox Test-DevBoxInteractive { $false }
        Get-DevBoxApiKey -EnvVar 'DEVBOX_TEST_KEY_UNSET' | Should -BeNullOrEmpty
    }
    It 'creates the user with devbox create-user as root' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @() } }
        Invoke-DevBoxCreateUser -Name 'DevBox-1.2.0' -UserName 'jdoe' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq '-d DevBox-1.2.0 -u root -- devbox create-user jdoe' }
        { Invoke-DevBoxCreateUser -Name 'D' -UserName 'bad;name' } | Should -Throw
    }
}

Describe 'Migration' {
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('DevBox-1.0.0', 'DevBox-1.2.0') } } -ParameterFilter { $ArgumentList[0] -eq '--list' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('jdoe') } } -ParameterFilter { ($ArgumentList -join ' ') -like '-d * -- id -un' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @() } } -ParameterFilter { $ArgumentList -contains 'chown' -or $ArgumentList[0] -eq '--unregister' }
        Mock -ModuleName DevBox Invoke-CmdExe { 0 }
    }
    It 'builds the byte-safe tar pipeline through cmd.exe' {
        $cmd = Get-DevBoxMigrationCommand -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' -FromUser 'old' -ToUser 'new'
        $cmd | Should -Be ('wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/old --anchored --exclude=./.m2/settings.xml --exclude=./.cache --exclude=./.vscode-server/bin --numeric-owner -cpf - . | wsl.exe -d DevBox-1.2.0 -u root -- tar -C /home/new --numeric-owner -xpf -')
    }
    It 'rejects names that could inject commands' {
        { Get-DevBoxMigrationCommand -From 'a&calc' -To 'b' -FromUser 'x' -ToUser 'y' } | Should -Throw
        { Get-DevBoxMigrationCommand -From 'a' -To 'b' -FromUser 'x|y' -ToUser 'y' } | Should -Throw
    }
    It 'copies, fixes ownership and keeps the old distro when removal is declined' {
        Invoke-DevBoxMigration -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-CmdExe -Times 1 -ParameterFilter { $CommandLine -like 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/jdoe *| wsl.exe -d DevBox-1.2.0 -u root -- tar -C /home/jdoe --numeric-owner -xpf -' }
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq '-d DevBox-1.2.0 -u root -- chown -R jdoe: /home/jdoe' }
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 0 -ParameterFilter { $ArgumentList[0] -eq '--unregister' }
    }
    It 'unregisters the old distro after confirmation (-Force)' {
        Invoke-DevBoxMigration -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' -RemoveOld -Force -Confirm:$false | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq '--unregister DevBox-1.0.0' }
    }
    It 'stops and keeps the old distro when the copy fails' {
        Mock -ModuleName DevBox Invoke-CmdExe { 1 }
        Invoke-DevBoxMigration -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' -RemoveOld -Force -Confirm:$false | Should -BeFalse
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 0 -ParameterFilter { $ArgumentList[0] -eq '--unregister' }
    }
    It 'makes no change with -WhatIf' {
        Invoke-DevBoxMigration -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' -RemoveOld -Force -WhatIf | Should -BeFalse
        Should -Invoke -ModuleName DevBox Invoke-CmdExe -Times 0
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 0 -ParameterFilter { $ArgumentList[0] -eq '--unregister' -or $ArgumentList -contains 'chown' }
    }
}

Describe 'Uninstall-DevBoxDistro' {
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('DevBox-1.2.0') } } -ParameterFilter { $ArgumentList[0] -eq '--list' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @() } } -ParameterFilter { $ArgumentList[0] -eq '--unregister' }
    }
    It 'unregisters with -Force' {
        Uninstall-DevBoxDistro -Name 'DevBox-1.2.0' -Force -Confirm:$false | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -ParameterFilter { $ArgumentList[0] -eq '--unregister' }
    }
    It 'does nothing with -WhatIf or for an unknown name' {
        Uninstall-DevBoxDistro -Name 'DevBox-1.2.0' -WhatIf | Should -BeFalse
        Uninstall-DevBoxDistro -Name 'Nope' -Force -Confirm:$false | Should -BeFalse
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 0 -ParameterFilter { $ArgumentList[0] -eq '--unregister' }
    }
}

Describe 'Self-test' {
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('  NAME STATE VERSION', '* DevBox-1.2.0 Stopped 2') } } -ParameterFilter { $ArgumentList[0] -eq '--list' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('1000') } } -ParameterFilter { ($ArgumentList -join ' ') -like '*-- id -u' }
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('DEVBOX_VERSION=1.2.0') } } -ParameterFilter { $ArgumentList -contains 'version' }
    }
    It 'reports every in-distro check' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 0; Output = @('{"ok": true, "checks": [{"name": "no /mnt/c", "ok": true, "detail": ""}, {"name": "java 8", "ok": true, "detail": "1.8.0"}]}') } } -ParameterFilter { $ArgumentList -contains 'selftest' }
        Invoke-DevBoxSelfTest -Name 'DevBox-1.2.0' -ExpectedVersion '1.2.0' | Should -BeTrue
        @(Get-DevBoxResult | Where-Object Name -Like 'Self-test: *').Count | Should -Be 5
    }
    It 'fails when a check fails or the output is not JSON' {
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 1; Output = @('{"ok": false, "checks": [{"name": "interop", "ok": false, "detail": "cmd.exe runnable"}]}') } } -ParameterFilter { $ArgumentList -contains 'selftest' }
        Invoke-DevBoxSelfTest -Name 'DevBox-1.2.0' | Should -BeFalse
        Mock -ModuleName DevBox Invoke-WslExe { [pscustomobject]@{ ExitCode = 127; Output = @('devbox: not found') } } -ParameterFilter { $ArgumentList -contains 'selftest' }
        Invoke-DevBoxSelfTest -Name 'DevBox-1.2.0' | Should -BeFalse
    }
}

Describe 'Log file' {
    It 'is created beside the script' {
        $dir = Join-Path $TestDrive 'logdir'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $p = Initialize-DevBoxLog -Directory $dir -Timestamp '20250101-120000'
        $p | Should -Be (Join-Path $dir 'Install-DevBox-20250101-120000.log')
        Write-DevBoxLog -Message 'hello' -Level Ok
        Get-Content $p -Raw | Should -BeLike '*OK hello*'
    }
    It 'falls back to the temp folder when the folder is not writable' {
        $p = Initialize-DevBoxLog -Directory (Join-Path $TestDrive 'does/not/exist') -Timestamp '20250101-120001'
        $p | Should -Be (Join-Path ([System.IO.Path]::GetTempPath()) 'Install-DevBox-20250101-120001.log')
        Remove-Item $p
    }
}
