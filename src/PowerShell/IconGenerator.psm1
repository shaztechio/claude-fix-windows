# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

<#
.SYNOPSIS
    Zero-dependency System.Drawing multi-resolution Windows .ico badge generator.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing

function ConvertFrom-HexColor {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Color
    )
    if ($Color -notmatch '^#([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})$') {
        throw ("Invalid hex color '{0}'. Expected #RRGGBB format (e.g. #D97757)." -f $Color)
    }
    $r = [Convert]::ToInt32($Matches[1], 16)
    $g = [Convert]::ToInt32($Matches[2], 16)
    $b = [Convert]::ToInt32($Matches[3], 16)
    return [System.Drawing.Color]::FromArgb(255, $r, $g, $b)
}

function Get-ProfileBadgeGlyph {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Label
    )
    $trimmed = $Label.Trim()
    foreach ($ch in $trimmed.ToCharArray()) {
        if ([char]::IsLetterOrDigit($ch)) {
            return ([string]$ch).ToUpperInvariant()
        }
    }
    return 'C'
}

function Get-RoundedRectanglePath {
    param(
        [Parameter(Mandatory = $true)]
        [float]$X,

        [Parameter(Mandatory = $true)]
        [float]$Y,

        [Parameter(Mandatory = $true)]
        [float]$Width,

        [Parameter(Mandatory = $true)]
        [float]$Height,

        [Parameter(Mandatory = $true)]
        [float]$Radius
    )
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $diameter = $Radius * 2.0
    $path.AddArc($X, $Y, $diameter, $diameter, 180, 90)
    $path.AddArc($X + $Width - $diameter, $Y, $diameter, $diameter, 270, 90)
    $path.AddArc($X + $Width - $diameter, $Y + $Height - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($X, $Y + $Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

function ConvertTo-BitmapFrameByte {
    param(
        [Parameter(Mandatory = $true)]
        [System.Drawing.Bitmap]$Bitmap,

        [Parameter(Mandatory = $true)]
        [int]$Size
    )
    $ms = New-Object System.IO.MemoryStream
    $bw = $null
    try {
        if ($Size -ge 256) {
            # Per Windows ICO spec, 256px frames are PNG-encoded
            $Bitmap.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
            return ,$ms.ToArray()
        }

        # Encode <= 48px frames as standard 32-bit BGRA DIB (required by inbox .NET 4.x csc.exe /win32icon)
        $rect = New-Object System.Drawing.Rectangle(0, 0, $Size, $Size)
        $bmpData = $Bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $pixelBytes = New-Object byte[] ($Size * $Size * 4)
        try {
            $stride = $bmpData.Stride
            for ($row = 0; $row -lt $Size; $row++) {
                $srcPtr = [IntPtr]::Add($bmpData.Scan0, $row * $stride)
                $dstOffset = ($Size - 1 - $row) * $Size * 4
                [System.Runtime.InteropServices.Marshal]::Copy($srcPtr, $pixelBytes, $dstOffset, $Size * 4)
            }
        }
        finally {
            $Bitmap.UnlockBits($bmpData)
        }

        $andRowBytes = [int]([Math]::Floor((($Size + 31) / 32)) * 4)
        $andMask = New-Object byte[] ($andRowBytes * $Size)
        for ($y = 0; $y -lt $Size; $y++) {
            for ($x = 0; $x -lt $Size; $x++) {
                $alpha = $pixelBytes[(($y * $Size + $x) * 4) + 3]
                if ($alpha -lt 128) {
                    $byteIndex = ($y * $andRowBytes) + [int][Math]::Floor($x / 8)
                    $bitMask = [byte](0x80 -shr ($x % 8))
                    $andMask[$byteIndex] = [byte]($andMask[$byteIndex] -bor $bitMask)
                }
            }
        }

        $bw = New-Object System.IO.BinaryWriter($ms)
        # BITMAPINFOHEADER (40 bytes)
        $bw.Write([uint32]40)                                      # biSize
        $bw.Write([int32]$Size)                                    # biWidth
        $bw.Write([int32]($Size * 2))                              # biHeight (XOR + AND)
        $bw.Write([uint16]1)                                       # biPlanes
        $bw.Write([uint16]32)                                      # biBitCount
        $bw.Write([uint32]0)                                       # biCompression (BI_RGB)
        $bw.Write([uint32]($pixelBytes.Length + $andMask.Length))  # biSizeImage
        $bw.Write([int32]0)                                        # biXPelsPerMeter
        $bw.Write([int32]0)                                        # biYPelsPerMeter
        $bw.Write([uint32]0)                                       # biClrUsed
        $bw.Write([uint32]0)                                       # biClrImportant
        $bw.Write($pixelBytes)
        $bw.Write($andMask)
        $bw.Flush()
        return ,$ms.ToArray()
    }
    finally {
        if ($null -ne $bw) { $bw.Dispose() }
        $ms.Dispose()
    }
}

function Write-MultiResIconFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [Parameter(Mandatory = $true)]
        [object[]]$FrameList
    )
    $parent = Split-Path -Path $OutputPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $icoStream = New-Object System.IO.MemoryStream
    $writer = New-Object System.IO.BinaryWriter($icoStream)
    try {
        # ICONDIR header (6 bytes): reserved=0, type=1 (ICO), count=N
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]$FrameList.Count)

        $offset = 6 + (16 * $FrameList.Count)
        foreach ($frame in $FrameList) {
            $dimByte = if ($frame.Size -ge 256) { [byte]0 } else { [byte]$frame.Size }
            $writer.Write($dimByte)                 # bWidth
            $writer.Write($dimByte)                 # bHeight
            $writer.Write([byte]0)                  # bColorCount
            $writer.Write([byte]0)                  # bReserved
            $writer.Write([uint16]1)                # wPlanes
            $writer.Write([uint16]32)               # wBitCount
            $writer.Write([uint32]$frame.Bytes.Length)
            $writer.Write([uint32]$offset)
            $offset += $frame.Bytes.Length
        }

        foreach ($frame in $FrameList) {
            $writer.Write([byte[]]$frame.Bytes)
        }
        $writer.Flush()
        [System.IO.File]::WriteAllBytes($OutputPath, $icoStream.ToArray())
    }
    finally {
        $writer.Dispose()
        $icoStream.Dispose()
    }
}

function ConvertTo-BadgeFrameByte {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Size,

        [Parameter(Mandatory = $true)]
        [string]$Glyph,

        [Parameter(Mandatory = $true)]
        [System.Drawing.Color]$FillColor
    )
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = $null
    $bgPath = $null
    $borderPath = $null
    $bgBrush = $null
    $borderPen = $null
    $textBrush = $null
    $font = $null
    $sf = $null

    try {
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear([System.Drawing.Color]::Transparent)

        $margin = [Math]::Max(1.0, [float]($Size * 0.06))
        $boxSize = [float]$Size - ($margin * 2.0)
        $radius = [Math]::Max(2.0, [float]($boxSize * 0.22))

        $bgPath = Get-RoundedRectanglePath -X $margin -Y $margin -Width $boxSize -Height $boxSize -Radius $radius
        $bgBrush = New-Object System.Drawing.SolidBrush($FillColor)
        $g.FillPath($bgBrush, $bgPath)

        # Subtle semi-transparent highlight border for crisp edges on both light and dark taskbars
        $borderWidth = [Math]::Max(1.0, [float]($Size * 0.03))
        $borderInset = $margin + ($borderWidth * 0.5)
        $borderBox = [float]$Size - ($borderInset * 2.0)
        $borderRadius = [Math]::Max(1.5, $radius - ($borderWidth * 0.5))
        $borderPath = Get-RoundedRectanglePath -X $borderInset -Y $borderInset -Width $borderBox -Height $borderBox -Radius $borderRadius
        $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(72, 255, 255, 255), $borderWidth)
        $g.DrawPath($borderPen, $borderPath)

        # Contrast-aware foreground text color
        $luminance = (0.299 * $FillColor.R) + (0.587 * $FillColor.G) + (0.114 * $FillColor.B)
        $fgColor = if ($luminance -gt 185) { [System.Drawing.Color]::FromArgb(255, 28, 28, 30) } else { [System.Drawing.Color]::White }
        $textBrush = New-Object System.Drawing.SolidBrush($fgColor)

        $fontSize = [Math]::Max(7.0, [float]($Size * 0.54))
        $font = New-Object System.Drawing.Font('Segoe UI', $fontSize, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment = [System.Drawing.StringAlignment]::Center
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $sf.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap

        $textRect = New-Object System.Drawing.RectangleF(0.0, [float]($Size * 0.03), [float]$Size, [float]$Size)
        $g.DrawString($Glyph, $font, $textBrush, $textRect, $sf)
        $g.Flush()

        return ,(ConvertTo-BitmapFrameByte -Bitmap $bmp -Size $Size)
    }
    finally {
        if ($null -ne $sf) { $sf.Dispose() }
        if ($null -ne $font) { $font.Dispose() }
        if ($null -ne $textBrush) { $textBrush.Dispose() }
        if ($null -ne $borderPen) { $borderPen.Dispose() }
        if ($null -ne $borderPath) { $borderPath.Dispose() }
        if ($null -ne $bgBrush) { $bgBrush.Dispose() }
        if ($null -ne $bgPath) { $bgPath.Dispose() }
        if ($null -ne $g) { $g.Dispose() }
        $bmp.Dispose()
    }
}

function ConvertTo-ProfileIconFromImage {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourcePath,

        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [int[]]$SizeList = @(16, 32, 48, 256)
    )
    if ([string]::IsNullOrWhiteSpace($SourcePath) -or -not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw ("Icon source file not found: '{0}'" -f $SourcePath)
    }

    $fullSource = [System.IO.Path]::GetFullPath($SourcePath)
    $fullOutput = [System.IO.Path]::GetFullPath($OutputPath)
    $ext = ([System.IO.Path]::GetExtension($fullSource)).ToLowerInvariant()

    if ($ext -notin @('.ico', '.png', '.jpg', '.jpeg', '.bmp', '.gif', '.exe')) {
        throw ("Unsupported icon file format '{0}'. Supported formats: .ico, .png, .jpg, .jpeg, .bmp, .gif, .exe." -f $ext)
    }

    if (-not $PSCmdlet.ShouldProcess($fullOutput, ('Install custom profile icon from {0}' -f $fullSource))) {
        return [pscustomobject]@{
            OutputPath = $fullOutput
            SourcePath = $fullSource
            Converted  = ($ext -ne '.ico')
            Created    = $false
        }
    }

    if ($ext -eq '.ico') {
        $rawBytes = [System.IO.File]::ReadAllBytes($fullSource)
        if ($rawBytes.Length -lt 22 -or [BitConverter]::ToUInt16($rawBytes, 0) -ne 0 -or [BitConverter]::ToUInt16($rawBytes, 2) -ne 1 -or [BitConverter]::ToUInt16($rawBytes, 4) -lt 1) {
            throw ("File '{0}' is not a valid Windows .ico file." -f $fullSource)
        }
        $parent = Split-Path -Path $fullOutput -Parent
        if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        if (-not [string]::Equals($fullSource, $fullOutput, [System.StringComparison]::OrdinalIgnoreCase)) {
            [System.IO.File]::WriteAllBytes($fullOutput, $rawBytes)
        }
        return [pscustomobject]@{
            OutputPath = $fullOutput
            SourcePath = $fullSource
            Converted  = $false
            Created    = $true
        }
    }

    $validSizes = @($SizeList | Where-Object { $_ -ge 16 -and $_ -le 256 } | Sort-Object -Unique)
    if ($validSizes.Count -eq 0) {
        throw 'At least one icon size between 16 and 256 must be provided.'
    }

    $extractedIcon = $null
    $srcImg = $null
    if ($ext -eq '.exe') {
        $extractedIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($fullSource)
        if ($null -eq $extractedIcon) {
            throw ("Could not extract an icon from executable '{0}'." -f $fullSource)
        }
        $srcImg = $extractedIcon.ToBitmap()
    }
    else {
        $srcImg = [System.Drawing.Image]::FromFile($fullSource)
    }
    try {
        $frames = New-Object 'System.Collections.Generic.List[object]'
        foreach ($sz in $validSizes) {
            $bmp = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $g = $null
            try {
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
                $g.Clear([System.Drawing.Color]::Transparent)

                # Aspect-preserving centered fit inside square icon canvas
                $scale = [Math]::Min(([double]$sz / [double]$srcImg.Width), ([double]$sz / [double]$srcImg.Height))
                $drawW = [float]([Math]::Max(1.0, $srcImg.Width * $scale))
                $drawH = [float]([Math]::Max(1.0, $srcImg.Height * $scale))
                $drawX = [float](($sz - $drawW) / 2.0)
                $drawY = [float](($sz - $drawH) / 2.0)
                $destRect = New-Object System.Drawing.RectangleF($drawX, $drawY, $drawW, $drawH)
                $g.DrawImage($srcImg, $destRect)
                $g.Flush()

                $frameBytes = ConvertTo-BitmapFrameByte -Bitmap $bmp -Size $sz
                $frames.Add([pscustomobject]@{
                    Size  = $sz
                    Bytes = $frameBytes
                }) | Out-Null
            }
            finally {
                if ($null -ne $g) { $g.Dispose() }
                $bmp.Dispose()
            }
        }

        Write-MultiResIconFile -OutputPath $fullOutput -FrameList $frames.ToArray()
    }
    finally {
        if ($null -ne $srcImg) { $srcImg.Dispose() }
        if ($null -ne $extractedIcon) { $extractedIcon.Dispose() }
    }

    return [pscustomobject]@{
        OutputPath = $fullOutput
        SourcePath = $fullSource
        Converted  = $true
        Created    = $true
    }
}

function New-ProfileIcon {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [Parameter(Mandatory = $true)]
        [string]$Label,

        [Parameter(Mandatory = $true)]
        [string]$Color,

        [int[]]$SizeList = @(16, 32, 48, 256)
    )
    $fillColor = ConvertFrom-HexColor -Color $Color
    $glyph = Get-ProfileBadgeGlyph -Label $Label
    $validSizes = @($SizeList | Where-Object { $_ -ge 16 -and $_ -le 256 } | Sort-Object -Unique)
    if ($validSizes.Count -eq 0) {
        throw 'At least one icon size between 16 and 256 must be provided.'
    }

    $fullOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    if (-not $PSCmdlet.ShouldProcess($fullOutputPath, ('Generate multi-resolution .ico badge ({0}, {1})' -f $glyph, $Color))) {
        return [pscustomobject]@{
            OutputPath = $fullOutputPath
            Glyph      = $glyph
            Color      = $Color.ToUpperInvariant()
            Sizes      = $validSizes
            Created    = $false
        }
    }

    $frames = New-Object 'System.Collections.Generic.List[object]'
    foreach ($sz in $validSizes) {
        $frameBytes = ConvertTo-BadgeFrameByte -Size $sz -Glyph $glyph -FillColor $fillColor
        $frames.Add([pscustomobject]@{
            Size  = $sz
            Bytes = $frameBytes
        }) | Out-Null
    }

    Write-MultiResIconFile -OutputPath $fullOutputPath -FrameList $frames.ToArray()

    return [pscustomobject]@{
        OutputPath = $fullOutputPath
        Glyph      = $glyph
        Color      = $Color.ToUpperInvariant()
        Sizes      = $validSizes
        Created    = $true
    }
}

Export-ModuleMember -Function @(
    'ConvertFrom-HexColor',
    'Get-ProfileBadgeGlyph',
    'New-ProfileIcon',
    'ConvertTo-ProfileIconFromImage'
)
