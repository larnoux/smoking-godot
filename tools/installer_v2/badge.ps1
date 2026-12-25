# Draw the maintenance badge on the game icon at every icon size.
param([string]$Source, [string]$Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$base = [Drawing.Image]::FromFile($Source)
$sizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
$writer = [IO.BinaryWriter]::new([IO.File]::Open($Output, 'CreateNew'))
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$sizes.Count)
    $offset = 6 + 16*$sizes.Count
    foreach ($n in $sizes) {
        $bitmap = [Drawing.Bitmap]::new($n, $n)
        $g = [Drawing.Graphics]::FromImage($bitmap)
        $g.SmoothingMode = 'AntiAlias'
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($base, 0, 0, $n, $n)
        $g.ScaleTransform($n/100.0, $n/100.0)
        $g.FillEllipse([Drawing.Brushes]::Black, 46, 46, 54, 54)
        $g.TranslateTransform(73,73)
        for ($i=0; $i -lt 8; $i++) {
            $g.FillRectangle([Drawing.Brushes]::Wheat, -4, -21, 8, 12)
            $g.RotateTransform(45)
        }
        $g.FillEllipse([Drawing.Brushes]::Wheat, -16,-16,32,32)
        $g.FillEllipse([Drawing.Brushes]::Black, -7,-7,14,14)
        $png = [IO.MemoryStream]::new()
        $bitmap.Save($png, [Drawing.Imaging.ImageFormat]::Png)
        $writer.Write([byte]($n%256))
        $writer.Write([byte]($n%256))
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([uint32]$png.Length)
        $writer.Write([uint32]$offset)
        $entry = $writer.BaseStream.Position
        $writer.BaseStream.Position = $offset
        $writer.Write($png.ToArray())
        $offset += $png.Length
        $writer.BaseStream.Position = $entry
        $png.Dispose()
        $g.Dispose()
        $bitmap.Dispose()
    }
} finally {
    $base.Dispose()
    $writer.Dispose()
}
