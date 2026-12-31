# Cuts a piece of a video to H.264 at 8 Mbit/s with Windows' own encoder, for yard_animals.py
param($In,$Out,[double]$Start,[double]$Stop,[int]$Width,[int]$Height,[int]$Fps)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null=[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime],[Windows.Storage.StorageFolder,Windows.Storage,ContentType=WindowsRuntime],[Windows.Media.Transcoding.MediaTranscoder,Windows.Media.Transcoding,ContentType=WindowsRuntime],[Windows.Media.MediaProperties.MediaEncodingProfile,Windows.Media.MediaProperties,ContentType=WindowsRuntime]
$m=[System.WindowsRuntimeSystemExtensions].GetMethods()|?{$_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1}
function Op($o,$t){$g=($m|?{$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'})[0].MakeGenericMethod($t);$k=$g.Invoke($null,@($o));$k.Wait();$k.Result}
$f=Op ([Windows.Storage.StorageFile]::GetFileFromPathAsync($In)) ([Windows.Storage.StorageFile])
$d=Op ([Windows.Storage.StorageFolder]::GetFolderFromPathAsync((Split-Path $Out))) ([Windows.Storage.StorageFolder])
$o=Op ($d.CreateFileAsync((Split-Path $Out -Leaf),[Windows.Storage.CreationCollisionOption]::ReplaceExisting)) ([Windows.Storage.StorageFile])
$p=[Windows.Media.MediaProperties.MediaEncodingProfile]::CreateMp4([Windows.Media.MediaProperties.VideoEncodingQuality]::HD1080p)
$p.Audio=$null;$p.Video.Width=$Width;$p.Video.Height=$Height;$p.Video.Bitrate=8000000;$p.Video.FrameRate.Numerator=$Fps;$p.Video.FrameRate.Denominator=1
$t=New-Object Windows.Media.Transcoding.MediaTranscoder
$t.TrimStartTime=[TimeSpan]::FromSeconds($Start);$t.TrimStopTime=[TimeSpan]::FromSeconds($Stop)
$r=Op ($t.PrepareFileTranscodeAsync($f,$o,$p)) ([Windows.Media.Transcoding.PrepareTranscodeResult])
if(-not $r.CanTranscode){"FAIL $($f.Name) $($r.FailureReason)";exit 1}
$g=($m|?{$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncActionWithProgress`1'})[0].MakeGenericMethod([double])
$g.Invoke($null,@($r.TranscodeAsync())).Wait()
