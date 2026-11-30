# Dessine l'icone "SC" (bulle violette) et ecrit SomniumCompanion.ico + un apercu PNG.
param([string]$OutIco, [string]$OutPng)
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $p
}

function New-IconBitmap([int]$s) {
    $bmp = New-Object System.Drawing.Bitmap($s, $s, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'; $g.InterpolationMode = 'HighQualityBicubic'
    $g.Clear([System.Drawing.Color]::Transparent)

    # bulle : rectangle arrondi + petite pointe en bas a gauche
    $m = [single]($s * 0.04)
    $bodyH = [single]($s * 0.76)
    $shape = New-RoundRect $m $m ($s - 2 * $m) $bodyH ([single]($s * 0.2))
    $shape.FillMode = 'Winding'
    $tail = [System.Drawing.PointF[]]@(
        (New-Object System.Drawing.PointF(($s * 0.20), ($m + $bodyH - $s * 0.06))),
        (New-Object System.Drawing.PointF(($s * 0.17), ($s * 0.97))),
        (New-Object System.Drawing.PointF(($s * 0.46), ($m + $bodyH - $s * 0.02)))
    )
    $shape.AddPolygon($tail)
    $rect = New-Object System.Drawing.RectangleF(0, 0, $s, $s)
    $c1 = [System.Drawing.ColorTranslator]::FromHtml('#9A7BFF'); $c2 = [System.Drawing.ColorTranslator]::FromHtml('#4A2DC4')
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, 55.0)
    $g.FillPath($brush, $shape)

    # lettres SC, centrees dans le corps de la bulle
    $ff = $null
    foreach ($n in 'Segoe UI Black', 'Arial Black', 'Segoe UI') { try { $f = New-Object System.Drawing.FontFamily($n); if ($f.Name -eq $n) { $ff = $f; break } } catch {} }
    $style = if ($ff.IsStyleAvailable([System.Drawing.FontStyle]::Italic)) { [int][System.Drawing.FontStyle]::Italic } else { [int][System.Drawing.FontStyle]::Bold }
    $txt = New-Object System.Drawing.Drawing2D.GraphicsPath
    $txt.AddString('SC', $ff, $style, 100.0, (New-Object System.Drawing.PointF(0, 0)), [System.Drawing.StringFormat]::GenericTypographic)
    $b = $txt.GetBounds()
    $targetW = $s * 0.66; $targetH = $bodyH * 0.56
    $k = [math]::Min($targetW / $b.Width, $targetH / $b.Height)
    $mx = New-Object System.Drawing.Drawing2D.Matrix
    $mx.Translate([single](($s - $b.Width * $k) / 2 - $b.X * $k), [single]($m + ($bodyH - $b.Height * $k) / 2 - $b.Y * $k))
    $mx.Scale([single]$k, [single]$k)
    $txt.Transform($mx)
    $g.FillPath([System.Drawing.Brushes]::White, $txt)
    $g.Dispose()
    $bmp
}

$sizes = 256, 128, 64, 48, 40, 32, 24, 20, 16
$pngs = foreach ($s in $sizes) {
    $bmp = New-IconBitmap $s
    $ms = New-Object IO.MemoryStream
    if ($s -eq 256) {
        # 256 px : PNG (format standard pour cette taille)
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        if ($OutPng) { $bmp.Save($OutPng, [System.Drawing.Imaging.ImageFormat]::Png) }
    } else {
        # petites tailles : bitmap classique 32 bits (lu par tous les programmes)
        $data = $bmp.LockBits((New-Object System.Drawing.Rectangle(0, 0, $s, $s)), 'ReadOnly', [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $px = New-Object byte[] ($s * $s * 4)
        [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $px, 0, $px.Length)
        $bmp.UnlockBits($data)
        $w = New-Object IO.BinaryWriter($ms)
        $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
        $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
        for ($y = $s - 1; $y -ge 0; $y--) { $w.Write($px, $y * $s * 4, $s * 4) }
        $maskRow = [int]([math]::Ceiling($s / 32.0) * 4)
        $w.Write((New-Object byte[] ($maskRow * $s)))
        $w.Flush()
    }
    $bmp.Dispose()
    , $ms.ToArray()
}

# fichier .ico : en-tete, table des tailles, puis les images
$fs = [IO.File]::Create($OutIco)
$bw = New-Object IO.BinaryWriter($fs)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]
    $bw.Write([byte]($s % 256)); $bw.Write([byte]($s % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
    $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Close(); $fs.Close()
"icone ecrite : $OutIco"
