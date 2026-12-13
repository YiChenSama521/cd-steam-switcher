# 简单 UI 辅助
function Format-Bytes { param([long]$Bytes);if($Bytes -ge 1GB){'{0:N1} GB'-f($Bytes/1GB)}elseif($Bytes -ge 1MB){'{0:N1} MB'-f($Bytes/1MB)}else{'{0:N0} KB'-f($Bytes/1KB)} }
