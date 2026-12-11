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
    It 'leaves .wslconfig unmanaged by default (template and code)' {
        $doc = Read-DevBoxJsonFile -Path (Join-Path $TemplateDir 'devbox.json')
        $doc.wslconfig.manage | Should -BeFalse
        (Resolve-DevBoxSetting -Config $doc).WslConfigManaged | Should -BeFalse
        (Resolve-DevBoxSetting -Config ([pscustomobject]@{ distro = [pscustomobject]@{ name = 'DevBox' } })).WslConfigManaged | Should -BeFalse
        (Resolve-DevBoxSetting -Config ([pscustomobject]@{ wslconfig = [pscustomobject]@{ manage = $true } })).WslConfigManaged | Should -BeTrue
        $schema = Read-DevBoxJsonFile -Path (Join-Path $SchemaDir 'devbox.schema.json')
        $schema.properties.wslconfig.properties.manage.default | Should -BeFalse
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
    It 'accepts a changed script that carries a valid Authenticode signature (re-signed by IT)' {
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'CN=Example IT'; Thumbprint = 'AB'; TrustedPublisher = $true } }
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value @(((& $h $wsl) + '  toolbox-wsl-1.2.0.wsl'), (('0' * 64) + '  Install-DevBox.ps1'))
        $r = @(Test-BundleHash -BundleDir $b -WslFile $wsl) | Where-Object File -EQ 'Install-DevBox.ps1'
        $r.Status | Should -Be 'Ok'
        $r.Detail | Should -BeLike '*valid Authenticode signature by CN=Example IT*'
    }
    It 'fails on a changed script without a valid Authenticode signature (<Status>)' -ForEach @(
        @{ Status = 'NotSigned' }, @{ Status = 'HashMismatch' }, @{ Status = 'NotTrusted' }, @{ Status = 'Unknown' }
    ) {
        $script:TestStatus = $Status
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = $script:TestStatus; Signer = ''; Thumbprint = ''; TrustedPublisher = $false } }
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value @(((& $h $wsl) + '  toolbox-wsl-1.2.0.wsl'), (('0' * 64) + '  Install-DevBox.ps1'))
        (@(Test-BundleHash -BundleDir $b -WslFile $wsl) | Where-Object File -EQ 'Install-DevBox.ps1').Status | Should -Be 'Error'
    }
}

Describe 'Bundle seal' {
    BeforeEach {
        $script:b = Join-Path $TestDrive ('seal' + [guid]::NewGuid().ToString('N'))
        foreach ($d in @('config/certs', 'config/kilo', 'ide/vscode', 'schemas')) { New-Item -ItemType Directory -Path (Join-Path $b $d) -Force | Out-Null }
        $script:wsl = Join-Path $b 'toolbox-wsl-1.2.0.wsl'
        [System.IO.File]::WriteAllBytes($wsl, [byte[]](0..255))
        Set-Content -Path (Join-Path $b 'config/devbox.json') -Value '{"distro": {"name": "DevBox"}}'
        Set-Content -Path (Join-Path $b 'config/certs/corp.crt') -Value 'pem'
        Set-Content -Path (Join-Path $b 'ide/vscode/server.tar.gz') -Value 'payload'
        Set-Content -Path (Join-Path $b 'schemas/devbox.schema.json') -Value '{}'
        Set-Content -Path (Join-Path $b 'Install-DevBox.ps1') -Value '# x'
        Set-Content -Path (Join-Path $b 'Install-DevBox-20250101-000000.log') -Value 'log'
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'CN=Example IT'; Thumbprint = 'AB12'; TrustedPublisher = $true } }
    }
    It 'round-trips the manifest, including quotes and non-ASCII file names' {
        $q = [string][char]0x2019
        $names = @{ "config/it's.json" = ('a' * 64); ('ide/caf' + [char]0x00E9 + $q + '.zip') = ('B' * 64); 'toolbox-wsl-1.2.0.wsl' = ('c' * 64) }
        $text = ConvertTo-DevBoxSealContent -Hashes $names -Created '2026-01-01T00:00:00Z'
        $text | Should -BeLike "*'aaaa*  config/it''s.json'*"
        $parsed = ConvertFrom-DevBoxSealContent -Text ($text + "# SIG # Begin signature block`r`n# 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd  x'`r`n")
        $parsed.Files.Count | Should -Be 3
        $parsed.Files["config/it's.json"] | Should -Be ('a' * 64)
        $parsed.Files[('ide/caf' + [char]0x00E9 + $q + '.zip')] | Should -Be ('b' * 64)
        $parsed.Created | Should -Be '2026-01-01T00:00:00Z'
    }
    It 'is a valid PowerShell data file' {
        $path = New-DevBoxSealManifest -BundleDir $b
        $data = Import-PowerShellDataFile -Path $path
        $data.FormatVersion | Should -Be 1
        @($data.Files).Count | Should -Be 6
    }
    It 'rejects a manifest without version or files' {
        { ConvertFrom-DevBoxSealContent -Text "@{ Files = @() }" } | Should -Throw '*FormatVersion*'
        { ConvertFrom-DevBoxSealContent -Text "@{`r`nFormatVersion = 1`r`n}" } | Should -Throw '*no file listed*'
    }
    It 'lists the image, scripts, schemas and every file under config/ and ide/, but not logs or itself' {
        $path = New-DevBoxSealManifest -BundleDir $b
        $files = (ConvertFrom-DevBoxSealContent -Text ([System.IO.File]::ReadAllText($path))).Files
        @($files.Keys | Sort-Object) | Should -Be @('config/certs/corp.crt', 'config/devbox.json', 'ide/vscode/server.tar.gz', 'Install-DevBox.ps1', 'schemas/devbox.schema.json', 'toolbox-wsl-1.2.0.wsl')
        $files['toolbox-wsl-1.2.0.wsl'] | Should -Be ((Get-FileHash -LiteralPath $wsl -Algorithm SHA256).Hash.ToLowerInvariant())
    }
    It 'refuses to seal a bundle without config/devbox.json' {
        Remove-Item (Join-Path $b 'config/devbox.json')
        { New-DevBoxSealManifest -BundleDir $b } | Should -Throw '*devbox.json*'
    }
    It 'writes nothing with -WhatIf' {
        New-DevBoxSealManifest -BundleDir $b -WhatIf | Should -BeNullOrEmpty
        Test-Path (Join-Path $b 'devbox-seal.psd1') | Should -BeFalse
    }
    It 'passes when the seal is signed by a Trusted Publisher and nothing changed' {
        $null = New-DevBoxSealManifest -BundleDir $b
        Set-Content -Path (Join-Path $b 'Install-DevBox-20250102-000000.log') -Value 'new log'
        $r = @(Test-DevBoxSeal -BundleDir $b)
        @($r | Where-Object Status -NE 'Ok').Count | Should -Be 0
        ($r | Where-Object Name -EQ 'Seal files').Detail | Should -BeLike '6 file(s) match*'
    }
    It 'fails when the seal is missing, and only warns with -SkipSignatureCheck' {
        @(Test-DevBoxSeal -BundleDir $b)[0].Status | Should -Be 'Error'
        @(Test-DevBoxSeal -BundleDir $b -SkipSignatureCheck)[0].Status | Should -Be 'Warn'
    }
    It 'fails on an unsigned or untrusted seal, and only warns with -SkipSignatureCheck' {
        $null = New-DevBoxSealManifest -BundleDir $b
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'CN=Other'; Thumbprint = 'EF'; TrustedPublisher = $false } }
        (@(Test-DevBoxSeal -BundleDir $b) | Where-Object Name -EQ 'Seal').Status | Should -Be 'Error'
        (@(Test-DevBoxSeal -BundleDir $b -SkipSignatureCheck) | Where-Object Name -EQ 'Seal').Status | Should -Be 'Warn'
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = ''; Thumbprint = ''; TrustedPublisher = $false } }
        (@(Test-DevBoxSeal -BundleDir $b) | Where-Object Name -EQ 'Seal').Status | Should -Be 'Error'
    }
    It 'fails on a changed, missing or added file, even with -SkipSignatureCheck' {
        $null = New-DevBoxSealManifest -BundleDir $b
        Add-Content -Path (Join-Path $b 'config/devbox.json') -Value ' '
        Remove-Item (Join-Path $b 'ide/vscode/server.tar.gz')
        Set-Content -Path (Join-Path $b 'config/certs/rogue.crt') -Value 'x'
        Set-Content -Path (Join-Path $b 'cosign.exe') -Value 'x'
        foreach ($skip in @($false, $true)) {
            $errors = @(Test-DevBoxSeal -BundleDir $b -SkipSignatureCheck:$skip | Where-Object Status -EQ 'Error' | ForEach-Object { $_.Detail })
            $errors | Should -Contain 'config/devbox.json: modified after sealing (SHA-256 differs)'
            $errors | Should -Contain 'ide/vscode/server.tar.gz: listed in the seal but missing'
            $errors | Should -Contain 'config/certs/rogue.crt: not covered by the seal (added after sealing)'
            $errors | Should -Contain 'cosign.exe: not covered by the seal (added after sealing)'
        }
    }
    It 'fails on a hidden file added after sealing' {
        $null = New-DevBoxSealManifest -BundleDir $b
        $hidden = Join-Path $b 'config/.hidden.json'
        Set-Content -Path $hidden -Value '{}'
        if ($IsWindows -or $PSVersionTable.PSVersion.Major -lt 6) { (Get-Item $hidden).Attributes = 'Hidden' }
        @(Test-DevBoxSeal -BundleDir $b | Where-Object { $_.Status -eq 'Error' -and $_.Detail -like 'config/.hidden.json*' }).Count | Should -Be 1
    }
    It 'refuses paths that leave the bundle' {
        $text = ConvertTo-DevBoxSealContent -Hashes @{ '../outside.txt' = ('a' * 64) } -Created 'x'
        Set-Content -Path (Join-Path $b 'devbox-seal.psd1') -Value $text
        @(Test-DevBoxSeal -BundleDir $b | Where-Object Detail -EQ '../outside.txt: invalid path in the seal').Count | Should -Be 1
    }
    It 'accepts a bundle without the image only with -AllowMissingImage' {
        $null = New-DevBoxSealManifest -BundleDir $b
        Remove-Item $wsl
        @(Test-DevBoxSeal -BundleDir $b | Where-Object Status -EQ 'Error').Count | Should -Be 1
        @(Test-DevBoxSeal -BundleDir $b -AllowMissingImage | Where-Object Status -EQ 'Error').Count | Should -Be 0
    }
    It 'checks the config/ entries against -ConfigDir and the image entry against -WslFile' {
        $null = New-DevBoxSealManifest -BundleDir $b
        $other = Join-Path $TestDrive ('cfg' + [guid]::NewGuid().ToString('N'))
        Copy-Item -Recurse (Join-Path $b 'config') $other
        $img = Join-Path $TestDrive ('img' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $img | Out-Null
        Move-Item $wsl (Join-Path $img 'toolbox-wsl-1.2.0.wsl')
        Remove-Item -Recurse (Join-Path $b 'config')
        @(Test-DevBoxSeal -BundleDir $b -ConfigDir $other -WslFile (Join-Path $img 'toolbox-wsl-1.2.0.wsl') | Where-Object Status -NE 'Ok').Count | Should -Be 0
        Set-Content -Path (Join-Path $other 'devbox.json') -Value '{"distro": {"name": "Evil"}}'
        @(Test-DevBoxSeal -BundleDir $b -ConfigDir $other -WslFile (Join-Path $img 'toolbox-wsl-1.2.0.wsl') | Where-Object Status -EQ 'Error').Detail | Should -Be 'config/devbox.json: modified after sealing (SHA-256 differs)'
    }
    Context 'Invoke-DevBoxSeal (Seal-DevBoxBundle.ps1)' {
        It 'needs a certificate unless -NoSign' {
            Invoke-DevBoxSeal -BundleDir $b | Should -Be 1
            Test-Path (Join-Path $b 'devbox-seal.psd1') | Should -BeFalse
        }
        It 'writes the manifest and warns that it is unsigned with -NoSign' {
            Invoke-DevBoxSeal -BundleDir $b -NoSign | Should -Be 0
            Test-Path (Join-Path $b 'devbox-seal.psd1') | Should -BeTrue
            @(Get-DevBoxResult | Where-Object { $_.Status -eq 'Warn' -and $_.Detail -like 'not signed*' }).Count | Should -Be 1
        }
        It 'signs the scripts first, then the seal, so that the seal records the signed scripts' {
            $global:SignedFiles = New-Object System.Collections.Generic.List[string]
            Mock -ModuleName DevBox Set-DevBoxAuthenticodeSignature { $global:SignedFiles.Add([System.IO.Path]::GetFileName($Path)); Add-Content -Path $Path -Value '# SIG # Begin signature block'; 'Valid' }
            Invoke-DevBoxSeal -BundleDir $b -Certificate 'fake-cert' -TimestampServer 'http://ts.example.invalid' -SignScripts | Should -Be 0
            @($global:SignedFiles) | Should -Be @('Install-DevBox.ps1', 'devbox-seal.psd1')
            Should -Invoke -ModuleName DevBox Set-DevBoxAuthenticodeSignature -Times 2 -ParameterFilter { $TimestampServer -eq 'http://ts.example.invalid' }
            @(Test-DevBoxSeal -BundleDir $b | Where-Object Status -NE 'Ok').Count | Should -Be 0
        }
        It 'fails when signing fails' {
            Mock -ModuleName DevBox Set-DevBoxAuthenticodeSignature { 'UnknownError' }
            Invoke-DevBoxSeal -BundleDir $b -Certificate 'fake-cert' | Should -Be 1
        }
    }
}

Describe 'Test-BundleSignature' {
    BeforeEach {
        $script:b = Join-Path $TestDrive ('s' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $b -Force | Out-Null
        $script:wsl = Join-Path $b 'toolbox-wsl-1.2.0.wsl'
        Set-Content -Path $wsl -Value 'x'
        Set-Content -Path ($wsl + '.sigstore.json') -Value '{}'
        $script:cosign = Join-Path $b 'cosign.exe'
        Set-Content -Path $cosign -Value 'fake cosign'
        $null = Initialize-DevBoxLog -Directory $TestDrive
    }
    It 'fails without cosign by default and only warns with -SkipSignatureCheck' {
        Mock -ModuleName DevBox Find-CosignExe { $null }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Error'
        (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification ([pscustomobject]@{ requireSignature = $false })).Status | Should -Be 'Error'
        (Test-BundleSignature -BundleDir $b -WslFile $wsl -SkipSignatureCheck).Status | Should -Be 'Warn'
    }
    It 'fails without a .sigstore.json bundle' {
        Mock -ModuleName DevBox Find-CosignExe { $script:cosign }
        Remove-Item ($wsl + '.sigstore.json')
        (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Error'
    }
    It 'expects the release workflow of this repository when no identity is configured' {
        Mock -ModuleName DevBox Find-CosignExe { $script:cosign }
        Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 0; Output = @('Verified OK') } }
        foreach ($v in @($null, [pscustomobject]@{ certificateIdentityRegexp = '' })) {
            (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v).Status | Should -Be 'Ok'
        }
        Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 2 -Exactly -ParameterFilter {
            $i = [array]::IndexOf($ArgumentList, '--certificate-identity-regexp')
            $ArgumentList[$i + 1] -eq '^https://github\.com/djguiaume/wsl2-ubuntu-java-kilocode/\.github/workflows/release\.yml@refs/tags/v.+$'
        }
        [regex]::IsMatch('https://github.com/someone/fork/.github/workflows/release.yml@refs/tags/v1.0.0', '^https://github\.com/djguiaume/wsl2-ubuntu-java-kilocode/\.github/workflows/release\.yml@refs/tags/v.+$') | Should -BeFalse
    }
    It 'calls cosign verify-blob with the bundle and identity' {
        Mock -ModuleName DevBox Find-CosignExe { $script:cosign }
        Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 0; Output = @('Verified OK') } }
        $v = [pscustomobject]@{ certificateIdentityRegexp = '^id$'; offline = $true; trustedRoot = 'trusted_root.json' }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v).Status | Should -Be 'Ok'
        Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 1 -ParameterFilter {
            $a = $ArgumentList -join ' '
            $a -like 'verify-blob --bundle *toolbox-wsl-1.2.0.wsl.sigstore.json --certificate-identity-regexp ^id$ --certificate-oidc-issuer https://token.actions.githubusercontent.com --trusted-root *trusted_root.json --offline *toolbox-wsl-1.2.0.wsl'
        }
    }
    It 'fails when cosign rejects the signature, even without -RequireSignature' {
        Mock -ModuleName DevBox Find-CosignExe { $script:cosign }
        Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 1; Output = @('error: none of the expected identities matched') } }
        (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Error'
    }
    Context 'cosign location and pin (#66)' {
        BeforeEach {
            Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 0; Output = @('  ______', 'GitVersion:    v2.4.1', 'GitCommit:     abc') } } -ParameterFilter { $ArgumentList[0] -eq 'version' }
            Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 0; Output = @('Verified OK') } } -ParameterFilter { $ArgumentList[0] -eq 'verify-blob' }
            $script:cosignHash = (Get-FileHash -LiteralPath $cosign -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        It 'prefers verification.cosignPath, then the bundle folder, then PATH' {
            $deployed = Join-Path $TestDrive ('dm' + [guid]::NewGuid().ToString('N') + '.exe')
            Set-Content -Path $deployed -Value 'deployed cosign'
            Find-CosignExe -BundleDir $b -ConfiguredPath $deployed | Should -Be $deployed
            Find-CosignExe -BundleDir $b | Should -Be $cosign
            Find-CosignExe -BundleDir $b -ConfiguredPath 'cosign.exe' | Should -Be $cosign
        }
        It 'expands environment variables in verification.cosignPath' {
            $env:DEVBOX_TEST_COSIGN_DIR = $b
            try { Find-CosignExe -BundleDir $TestDrive -ConfiguredPath '%DEVBOX_TEST_COSIGN_DIR%/cosign.exe' | Should -Be $cosign }
            finally { Remove-Item Env:DEVBOX_TEST_COSIGN_DIR }
        }
        It 'does not fall back to the bundle or PATH when the configured cosignPath is missing' {
            Find-CosignExe -BundleDir $b -ConfiguredPath (Join-Path $TestDrive 'missing/cosign.exe') | Should -BeNullOrEmpty
            $r = Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification ([pscustomobject]@{ cosignPath = (Join-Path $TestDrive 'missing/cosign.exe') })
            $r.Status | Should -Be 'Error'
            $r.Detail | Should -BeLike '*verification.cosignPath*no fallback*'
            Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 0
        }
        It 'parses the cosign version (<Case>)' -ForEach @(
            @{ Case = 'text'; Text = @('GitVersion:    v2.4.1', 'GitCommit: x'); Expected = '2.4.1' }
            @{ Case = 'json'; Text = @('{"gitVersion": "v2.5.0-rc.1", "gitCommit": "x"}'); Expected = '2.5.0-rc.1' }
            @{ Case = 'garbage'; Text = @('usage: cosign'); Expected = $null }
        ) {
            ConvertFrom-CosignVersionOutput -Text $Text | Should -Be $Expected
        }
        It 'logs the path, SHA-256 and version of an unpinned cosign as a warning' {
            (Test-BundleSignature -BundleDir $b -WslFile $wsl).Status | Should -Be 'Ok'
            $w = @(Get-DevBoxResult | Where-Object { $_.Name -eq 'cosign' })
            $w.Status | Should -Be 'Warn'
            $w.Detail | Should -BeLike ('*cosign.exe, version 2.4.1, SHA-256 ' + $cosignHash + '; not pinned*')
        }
        It 'accepts a cosign that matches the pinned SHA-256 and version' {
            $v = [pscustomobject]@{ cosignSha256 = $cosignHash.ToUpperInvariant(); cosignVersion = 'v2.4.1' }
            (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v).Status | Should -Be 'Ok'
            (@(Get-DevBoxResult | Where-Object Name -EQ 'cosign')).Status | Should -Be 'Ok'
        }
        It 'refuses, without running it, a cosign whose SHA-256 is not the pinned one' {
            $v = [pscustomobject]@{ cosignSha256 = ('0' * 64) }
            $r = Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v
            $r.Status | Should -Be 'Error'
            (@(Get-DevBoxResult | Where-Object Name -EQ 'cosign')).Detail | Should -BeLike '*does not match the pinned verification.cosignSha256*'
            Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 0
        }
        It 'refuses a cosign whose version is not the pinned one' {
            $v = [pscustomobject]@{ cosignSha256 = $cosignHash; cosignVersion = '2.5.0' }
            (Test-BundleSignature -BundleDir $b -WslFile $wsl -Verification $v).Status | Should -Be 'Error'
            (@(Get-DevBoxResult | Where-Object Name -EQ 'cosign')).Detail | Should -BeLike '*version 2.4.1 is not the pinned verification.cosignVersion 2.5.0*'
            Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 0 -ParameterFilter { $ArgumentList[0] -eq 'verify-blob' }
        }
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

Describe 'Test-DevBoxHostHardening' {
    BeforeAll {
        $script:FullPack = @{ AllowWSL = 1; AllowInboxWSL = 0; AllowWSL1 = 0; AllowKernelUserSetting = 0; AllowKernelCommandLineUserSetting = 0; AllowSystemDistroUserSetting = 0; AllowDebugShell = 0; AllowNestedVirtualization = 0; AllowKernelDebugUserSetting = 0; AllowNetworkingModeUserSetting = 0; AllowFirewallUserSetting = 0; AllowDiskMount = 0; AllowWSLContainerPrivileged = 0 }
    }
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { $script:FullPack.Clone() }
        Mock -ModuleName DevBox Get-DevBoxHyperVFirewallState { [pscustomobject]@{ Available = $true; Enabled = 'True'; DefaultOutboundAction = 'Block'; Error = '' } }
    }
    It 'records no warning when the policy pack and a default-deny Hyper-V firewall are in place' {
        Test-DevBoxHostHardening | Should -Be 0
        @(Get-DevBoxResult | Where-Object Status -NE 'Ok').Count | Should -Be 0
    }
    It 'warns when no WSL policy is applied' {
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { @{} }
        Test-DevBoxHostHardening | Should -Be 1
        (@(Get-DevBoxResult | Where-Object Name -EQ 'Host policy')).Detail | Should -BeLike '*not applied*HKLM\Software\Policies\WSL*'
    }
    It 'lists the policies that are missing or not as recommended' {
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { $h = $script:FullPack.Clone(); $h.Remove('AllowDebugShell'); $h['AllowWSL1'] = 1; $h }
        Test-DevBoxHostHardening | Should -Be 1
        $d = (@(Get-DevBoxResult | Where-Object Name -EQ 'Host policy')).Detail
        $d | Should -BeLike '*AllowWSL1=1*'
        $d | Should -BeLike '*AllowDebugShell not set*'
    }
    It 'warns when the Hyper-V firewall is <Case>' -ForEach @(
        @{ Case = 'not available'; State = @{ Available = $false; Enabled = ''; DefaultOutboundAction = ''; Error = '' }; Expect = '*not available*' }
        @{ Case = 'unreadable'; State = @{ Available = $true; Enabled = ''; DefaultOutboundAction = ''; Error = 'Access denied' }; Expect = '*could not be read (Access denied)*' }
        @{ Case = 'disabled'; State = @{ Available = $true; Enabled = 'False'; DefaultOutboundAction = 'Block'; Error = '' }; Expect = '*disabled for WSL*' }
        @{ Case = 'allowing outbound'; State = @{ Available = $true; Enabled = 'True'; DefaultOutboundAction = 'Allow'; Error = '' }; Expect = '*is Allow, not Block*' }
        @{ Case = 'not configured'; State = @{ Available = $true; Enabled = 'NotConfigured'; DefaultOutboundAction = ''; Error = '' }; Expect = '*is not configured, not Block*' }
    ) {
        $script:TestFw = [pscustomobject]$State
        Mock -ModuleName DevBox Get-DevBoxHyperVFirewallState { $script:TestFw }
        Test-DevBoxHostHardening | Should -Be 1
        (@(Get-DevBoxResult | Where-Object Name -EQ 'Hyper-V firewall')).Detail | Should -BeLike $Expect
    }
}

Describe 'Get-DevBoxHyperVFirewallState' {
    It 'reports Available=$false where the NetSecurity cmdlets are absent' {
        Mock -ModuleName DevBox Get-Command { $null } -ParameterFilter { $Name -like 'Get-NetFirewallHyperV*' }
        (Get-DevBoxHyperVFirewallState).Available | Should -BeFalse
    }
    It 'reads the WSL VM setting' {
        Mock -ModuleName DevBox Get-Command { { [pscustomobject]@{ Name = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'; Enabled = 'True'; DefaultOutboundAction = 'Block' } } } -ParameterFilter { $Name -eq 'Get-NetFirewallHyperVVMSetting' }
        $fw = Get-DevBoxHyperVFirewallState
        $fw.Available | Should -BeTrue
        $fw.DefaultOutboundAction | Should -Be 'Block'
    }
    It 'falls back to the per-profile defaults when the VM setting is NotConfigured (<Case>)' -ForEach @(
        @{ Case = 'all block'; Actions = @('Block', 'Block', 'Block'); Expected = 'Block' }
        @{ Case = 'one allows'; Actions = @('Block', 'Allow', 'Block'); Expected = 'Allow' }
    ) {
        $script:TestActions = $Actions
        Mock -ModuleName DevBox Get-Command { { [pscustomobject]@{ Enabled = 'NotConfigured'; DefaultOutboundAction = 'NotConfigured' } } } -ParameterFilter { $Name -eq 'Get-NetFirewallHyperVVMSetting' }
        Mock -ModuleName DevBox Get-Command { { foreach ($a in $script:TestActions) { [pscustomobject]@{ VMCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'; Enabled = 'True'; DefaultOutboundAction = $a } }; [pscustomobject]@{ VMCreatorId = '{OTHER}'; Enabled = 'True'; DefaultOutboundAction = 'Allow' } } } -ParameterFilter { $Name -eq 'Get-NetFirewallHyperVProfile' }
        (Get-DevBoxHyperVFirewallState).DefaultOutboundAction | Should -Be $Expected
    }
    It 'records an error instead of throwing when the settings cannot be read' {
        Mock -ModuleName DevBox Get-Command { { throw 'Access denied' } } -ParameterFilter { $Name -eq 'Get-NetFirewallHyperVVMSetting' }
        $fw = Get-DevBoxHyperVFirewallState
        $fw.Available | Should -BeTrue
        $fw.Error | Should -BeLike '*Access denied*'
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
        $cmd | Should -Be ('wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/old --anchored --exclude=./.m2/settings.xml --exclude=./.cache --exclude=./.vscode-server/bin --numeric-owner -cpf - . | wsl.exe -d DevBox-1.2.0 -u new -- tar -C /home/new --no-same-owner -xpf -')
    }
    It 'rejects names that could inject commands' {
        { Get-DevBoxMigrationCommand -From 'a&calc' -To 'b' -FromUser 'x' -ToUser 'y' } | Should -Throw
        { Get-DevBoxMigrationCommand -From 'a' -To 'b' -FromUser 'x|y' -ToUser 'y' } | Should -Throw
    }
    It 'copies, fixes ownership and keeps the old distro when removal is declined' {
        Invoke-DevBoxMigration -From 'DevBox-1.0.0' -To 'DevBox-1.2.0' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Invoke-CmdExe -Times 1 -ParameterFilter { $CommandLine -like 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/jdoe *| wsl.exe -d DevBox-1.2.0 -u jdoe -- tar -C /home/jdoe --no-same-owner -xpf -' }
        Should -Invoke -ModuleName DevBox Invoke-WslExe -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq '-d DevBox-1.2.0 -u root -- chown -R -h jdoe: /home/jdoe' }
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

Describe 'Drift check task (#61)' {
    BeforeAll {
        $script:CreatedStubs = @(. (Join-Path $PSScriptRoot 'ScheduledTaskStubs.ps1'))
    }
    AfterAll {
        foreach ($n in $script:CreatedStubs) { Remove-Item -Path ('function:global:' + $n) }
    }
    BeforeEach {
        $null = Initialize-DevBoxLog -Directory $TestDrive
        $script:out = Join-Path $TestDrive ('drift-' + [guid]::NewGuid().ToString('N'))
        Mock -ModuleName DevBox Get-DevBoxCurrentUserId { 'CORP\jdoe' }
        Mock -ModuleName DevBox Register-ScheduledTask { }
        Mock -ModuleName DevBox Get-ScheduledTask { }
        Mock -ModuleName DevBox Unregister-ScheduledTask { }
    }
    It 'reads the opt-in settings with their defaults' {
        $d = Get-DevBoxDriftCheckSetting -DriftCheck $null
        $d.Enabled | Should -BeFalse
        $d.Schedule | Should -Be 'daily'
        $d.Time | Should -Be '10:00'
        $d.OutputDir | Should -BeLike '*DevBox?drift'
        (Get-DevBoxDriftCheckSetting -DriftCheck ([pscustomobject]@{ enabled = $true; outputDir = 'D:\drift'; schedule = 'logon' })).Schedule | Should -Be 'logon'
    }
    It 'runs devbox check --json as the default user and redirects it byte for byte with cmd.exe' {
        $c = Get-DevBoxDriftTaskCommand -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputFile 'C:\Users\J D\AppData\Local\DevBox\drift\devbox-check-DevBox.json' -ErrorFile 'C:\x\e.err'
        $c.Execute | Should -Be 'cmd.exe'
        $c.Argument | Should -Be '/d /s /c "wsl.exe -d DevBox-1.2.0 -u jdoe -- devbox check --json > "C:\Users\J D\AppData\Local\DevBox\drift\devbox-check-DevBox.json" 2> "C:\x\e.err""'
    }
    It 'refuses names and paths that cmd.exe would interpret (<Case>)' -ForEach @(
        @{ Case = 'distro'; Name = 'a&b'; User = 'jdoe'; Out = 'C:\o.json' }
        @{ Case = 'user'; Name = 'DevBox'; User = 'x;rm'; Out = 'C:\o.json' }
        @{ Case = 'path with %'; Name = 'DevBox'; User = 'jdoe'; Out = 'C:\%TEMP%\o.json' }
        @{ Case = 'path with quote'; Name = 'DevBox'; User = 'jdoe'; Out = 'C:\a"&calc&"\o.json' }
    ) {
        { Get-DevBoxDriftTaskCommand -Name $Name -UserName $User -OutputFile $Out -ErrorFile 'C:\e.err' } | Should -Throw
    }
    It 'registers a per-user, non-elevated daily task and creates the output folder' {
        Register-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputDir $out -Schedule daily -Time '10:30' | Should -BeTrue
        Test-Path $out | Should -BeTrue
        $expectedArgs = '/d /s /c "wsl.exe -d DevBox-1.2.0 -u jdoe -- devbox check --json > "' + (Join-Path $out 'devbox-check-DevBox.json') + '" 2> "' + (Join-Path $out 'devbox-check-DevBox.err') + '""'
        Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $a = @($Action)[0]
            $t = @($Trigger)[0]
            $TaskName -eq 'DevBox-DriftCheck-DevBox' -and $TaskPath -eq '\' -and $Force -and
            $a.Execute -eq 'cmd.exe' -and $a.Arguments -eq $expectedArgs -and
            $Principal.UserId -eq 'CORP\jdoe' -and [string]$Principal.LogonType -eq 'Interactive' -and [string]$Principal.RunLevel -eq 'Limited' -and
            (($t.PSObject.Properties['Daily'] -and $t.Daily -and $t.At.Hour -eq 10 -and $t.At.Minute -eq 30) -or ([string]$t.StartBoundary -like '*T10:30:00*'))
        }
        (@(Get-DevBoxResult | Where-Object Name -EQ 'Drift check task')).Status | Should -Be 'Ok'
    }
    It 'registers an at-logon trigger for the current user' {
        Register-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputDir $out -Schedule logon | Should -BeTrue
        Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $t = @($Trigger)[0]
            ($t.PSObject.Properties['AtLogOn'] -and $t.AtLogOn -and $t.User -eq 'CORP\jdoe') -or ([string]$t.UserId -eq 'CORP\jdoe')
        }
    }
    It 'changes nothing with -WhatIf' {
        Register-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputDir $out -WhatIf | Should -BeFalse
        Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 0
        Test-Path $out | Should -BeFalse
    }
    It 'warns instead of failing when the task cannot be registered' {
        Mock -ModuleName DevBox Register-ScheduledTask { throw 'Access is denied' }
        Register-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputDir $out | Should -BeFalse
        (@(Get-DevBoxResult | Where-Object Name -EQ 'Drift check task')).Detail | Should -BeLike '*Access is denied*'
    }
    It 'warns when the ScheduledTasks module is not available' {
        Mock -ModuleName DevBox Get-Command { $null } -ParameterFilter { $Name -eq 'Register-ScheduledTask' }
        Register-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -UserName 'jdoe' -OutputDir $out | Should -BeFalse
        (@(Get-DevBoxResult | Where-Object Name -EQ 'Drift check task')).Status | Should -Be 'Warn'
    }
    It 'removes the task, only when it targets the given distribution' {
        Mock -ModuleName DevBox Get-ScheduledTask { [pscustomobject]@{ TaskName = 'DevBox-DriftCheck-DevBox'; Actions = @([pscustomobject]@{ Execute = 'cmd.exe'; Arguments = '/d /s /c "wsl.exe -d DevBox-1.2.0 -u jdoe -- devbox check --json > "x" 2> "y""' }) } }
        Unregister-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.0.0' | Should -BeFalse
        Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 0
        Unregister-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' -WhatIf | Should -BeFalse
        Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 0
        Unregister-DevBoxDriftCheckTask -BaseName 'DevBox' -Name 'DevBox-1.2.0' | Should -BeTrue
        Unregister-DevBoxDriftCheckTask -BaseName 'DevBox' | Should -BeTrue
        Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 2 -Exactly -ParameterFilter { $TaskName -eq 'DevBox-DriftCheck-DevBox' -and $TaskPath -eq '\' }
    }
    It 'does nothing when there is no task' {
        Unregister-DevBoxDriftCheckTask -BaseName 'DevBox' | Should -BeFalse
        Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 0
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
