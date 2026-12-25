# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:IconModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\IconGenerator.psm1')).Path
    Import-Module $script:IconModule -Force
}

Describe 'IconGenerator' {
    It 'Parses valid hex colors and rejects invalid ones' {
        $c = ConvertFrom-HexColor -Color '#4a90d9'
        $c.R | Should -Be 0x4A
        $c.G | Should -Be 0x90
        $c.B | Should -Be 0xD9

        { ConvertFrom-HexColor -Color 'not-a-color' } | Should -Throw
        { ConvertFrom-HexColor -Color '#123' } | Should -Throw
    }

    It 'Extracts uppercase alphanumeric badge glyphs' {
        Get-ProfileBadgeGlyph -Label 'work' | Should -Be 'W'
        Get-ProfileBadgeGlyph -Label '  3rd-party' | Should -Be '3'
        Get-ProfileBadgeGlyph -Label '---' | Should -Be 'C'
    }

    It 'Generates a valid multi-resolution PNG-backed .ico file (16, 32, 48, 256)' {
        $icoPath = Join-Path $TestDrive ('badge-' + [guid]::NewGuid().ToString('N') + '.ico')

        $whatIfRes = New-ProfileIcon -OutputPath $icoPath -Label 'Work' -Color '#D97757' -WhatIf
        $whatIfRes.Created | Should -BeFalse
        Test-Path -LiteralPath $icoPath | Should -BeFalse

        $res = New-ProfileIcon -OutputPath $icoPath -Label 'Work' -Color '#D97757'
        $res.Created | Should -BeTrue
        $res.Glyph | Should -Be 'W'
        Test-Path -LiteralPath $icoPath -PathType Leaf | Should -BeTrue

        $bytes = [System.IO.File]::ReadAllBytes($icoPath)
        $bytes.Length | Should -BeGreaterThan 200

        # ICO header: reserved=0, type=1, count=4
        [BitConverter]::ToUInt16($bytes, 0) | Should -Be 0
        [BitConverter]::ToUInt16($bytes, 2) | Should -Be 1
        [BitConverter]::ToUInt16($bytes, 4) | Should -Be 4

        # Check directory entry widths: 16, 32, 48, 0 (256px)
        $bytes[6] | Should -Be 16
        $bytes[22] | Should -Be 32
        $bytes[38] | Should -Be 48
        $bytes[54] | Should -Be 0

        # First frame (16px) starts with a 40-byte BITMAPINFOHEADER (DIB for csc.exe /win32icon)
        $firstOffset = [BitConverter]::ToUInt32($bytes, 6 + 12)
        [BitConverter]::ToUInt32($bytes, $firstOffset) | Should -Be 40

        # Last frame (256px) starts with a PNG signature (89 50 4E 47)
        $lastOffset = [BitConverter]::ToUInt32($bytes, 54 + 12)
        $bytes[$lastOffset] | Should -Be 0x89
        $bytes[$lastOffset + 1] | Should -Be 0x50
        $bytes[$lastOffset + 2] | Should -Be 0x4E
        $bytes[$lastOffset + 3] | Should -Be 0x47
    }
}
