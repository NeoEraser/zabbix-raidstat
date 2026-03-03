# Функция для обрезки пробелов в начале и конце строки
function Trim-SpacesLeftAndRight {
    param([string]$InputString)
    return $InputString.Trim()
}

# Функция для получения данных от RAID утилиты
function Get-CommandOutput {
    param(
        [string]$ExecPath,
        [string[]]$Arguments
    )
    
    $timeout = 10
    $processStartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $processStartInfo.FileName = $ExecPath
    $processStartInfo.Arguments = $Arguments -join ' '
    $processStartInfo.RedirectStandardOutput = $true
    $processStartInfo.RedirectStandardError = $true
    $processStartInfo.UseShellExecute = $false
    
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $processStartInfo
    
    $process.Start() | Out-Null
    $timeouted = $null
    
    if (-not $process.WaitForExit($timeout * 1000)) {
        $process.Kill()
        $timeouted = $true
    }
    
    $output = $process.StandardOutput.ReadToEnd()
    $error = $process.StandardError.ReadToEnd()
    
    if ($env:RAIDSTAT_DEBUG -eq 'y') {
        Write-Host "Command '$ExecPath $($Arguments -join ' ')' output is:"
        Write-Host "'''"
        Write-Host $output
        Write-Host "'''"
    }
    
    if ($timeouted) {
        Write-Host "Command '$ExecPath' timed out."
        exit 1
    }
    
    if ($process.ExitCode -ne 0) {
        Write-Host "Error executing command '$ExecPath $($Arguments -join ' ')': $error"
        exit 1
    }
    
    return [System.Text.Encoding]::UTF8.GetBytes($output)
}

# Функция для получения данных из регулярного выражения (первая группа)
function Get-RegexpSubmatch {
    param(
        [byte[]]$Buffer,
        [string]$Pattern
    )
    
    $inputString = [System.Text.Encoding]::UTF8.GetString($Buffer)
    $match = [regex]::Match($inputString, $Pattern)
    $result = $null
    
    if ($match.Success) {
        $result = $match.Groups[1].Value
    }
    
    if ($env:RAIDSTAT_DEBUG -eq 'y') {
        Write-Host "Regexp is '$Pattern'"
        if ($match.Success) {
            Write-Host "Result is '$($match.Groups[0].Value)'"
        }
        Write-Host "Input data is:"
        Write-Host "'''"
        Write-Host $inputString
        Write-Host "'''"
    }
    
    return $result
}

# Функция для получения всех совпадений из регулярного выражения
function Get-RegexpAllSubmatch {
    param(
        [byte[]]$Buffer,
        [string]$Pattern
    )
    
    $inputString = [System.Text.Encoding]::UTF8.GetString($Buffer)
    $matches = [regex]::Matches($inputString, $Pattern)
    $data = @()
    
    foreach ($match in $matches) {
        if ($match.Success) {
            $data += $match.Groups[1].Value
        }
    }
    
    if ($env:RAIDSTAT_DEBUG -eq 'y') {
        Write-Host "Regexp is '$Pattern'"
        Write-Host "Result is '$($data -join ', ')'"
        Write-Host "Input data is:"
        Write-Host "'''"
        Write-Host $inputString
        Write-Host "'''"
    }
    
    return $data
}

# Функция для преобразования в JSON
function ConvertTo-JSONData {
    param(
        [object]$Data,
        [int]$Indent = 0
    )
    
    try {
        if ($Indent -gt 0) {
            $JSON = $Data | ConvertTo-Json -Depth 10
            # Добавляем отступы вручную
            $indentStr = ' ' * $Indent
            $JSON = $JSON -split "`n" | ForEach-Object { $indentStr + $_ } | Join-String -Separator "`n"
        } else {
            $JSON = $Data | ConvertTo-Json -Depth 10 -Compress
        }
        
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($JSON)
        return $bytes
    }
    catch {
        Write-Host "Error marshalling JSON: $($_.Exception.Message)"
        exit 1
    }
}

# Функция для получения ID контроллеров
function Get-ControllersIDs {
    param([string]$ExecPath)
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', 'all', 'show')
    return Get-RegexpAllSubmatch -Buffer $inputData -Pattern 'in Slot (.*?)[\s]'
}

# Функция для получения ID логических дисков
function Get-LogicalDrivesIDs {
    param(
        [string]$ExecPath,
        [string]$ControllerID
    )
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', "slot=$ControllerID", 'ld', 'all', 'show')
    return Get-RegexpAllSubmatch -Buffer $inputData -Pattern 'logicaldrive (.*?)[\s]'
}

# Функция для получения ID физических дисков
function Get-PhysicalDrivesIDs {
    param(
        [string]$ExecPath,
        [string]$ControllerID
    )
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', "slot=$ControllerID", 'pd', 'all', 'show')
    return Get-RegexpAllSubmatch -Buffer $inputData -Pattern 'physicaldrive (.*?)[\s]'
}

# Функция для получения статуса контроллера
function Get-ControllerStatus {
    param(
        [string]$ExecPath,
        [string]$ControllerID,
        [int]$Indent = 0
    )
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', "slot=$ControllerID", 'show', 'status')
    $status = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Controller Status *: (.*)'
    $model = Get-RegexpSubmatch -Buffer $inputData -Pattern '(.*) in Slot'
    $batteryStatus = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Battery/Capacitor Status *: (.*)'
    $cacheStatus = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Cache Status *: (.*)'
    
    $data = @{
        status = (Trim-SpacesLeftAndRight -InputString $status)
        model = (Trim-SpacesLeftAndRight -InputString $model)
        batterystatus = (Trim-SpacesLeftAndRight -InputString $batteryStatus)
        cachestatus = (Trim-SpacesLeftAndRight -InputString $cacheStatus)
    }
    
    $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
    $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
    return $jsonBytes
}

# Функция для получения статуса логического диска
function Get-LDStatus {
    param(
        [string]$ExecPath,
        [string]$ControllerID,
        [string]$DeviceID,
        [int]$Indent = 0
    )
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', "slot=$ControllerID", 'ld', $DeviceID, 'show', 'detail')
    $status = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Status *: (.*)'
    $size = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Size *: (.*)'
    
    $data = @{
        status = (Trim-SpacesLeftAndRight -InputString $status)
        size = (Trim-SpacesLeftAndRight -InputString $size)
    }
    
    $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
    $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
    return $jsonBytes
}

# Функция для получения статуса физического диска
function Get-PDStatus {
    param(
        [string]$ExecPath,
        [string]$ControllerID,
        [string]$DeviceID,
        [int]$Indent = 0
    )
    
    $inputData = Get-CommandOutput -ExecPath $ExecPath -Arguments @('ctrl', "slot=$ControllerID", 'pd', $DeviceID, 'show', 'detail')
    $status = Get-RegexpSubmatch -Buffer $inputData -Pattern '[\s]{2}Status: (.*)'
    $model = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Model: (.*)'
    $size = Get-RegexpSubmatch -Buffer $inputData -Pattern '[\s]{2}Size: (.*)'
    $currentTemperature = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Current Temperature \(C\): (.*)'
    $maximumTemperature = Get-RegexpSubmatch -Buffer $inputData -Pattern 'Maximum Temperature \(C\): (.*)'
    
    $data = @{
        status = (Trim-SpacesLeftAndRight -InputString $status)
        model = (Trim-SpacesLeftAndRight -InputString $model)
        size = (Trim-SpacesLeftAndRight -InputString $size)
        currenttemperature = (Trim-SpacesLeftAndRight -InputString $currentTemperature)
        maximumtemperature = (Trim-SpacesLeftAndRight -InputString $maximumTemperature)
    }
    
    $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
    $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
    return $jsonBytes
}