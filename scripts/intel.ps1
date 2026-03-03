# intel.ps1 - Плагин для работы с RAID контроллерами Intel RSTe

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
    $processStartInfo.CreateNoWindow = $true
    $processStartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $processStartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $processStartInfo
    
    try {
        $process.Start() | Out-Null
        
        # Читаем вывод асинхронно
        $output = $process.StandardOutput.ReadToEnd()
        $error = $process.StandardError.ReadToEnd()
        
        if (-not $process.WaitForExit($timeout * 1000)) {
            $process.Kill()
            if ($env:RAIDSTAT_DEBUG -eq 'y') {
                Write-Host "Command '$ExecPath $($Arguments -join ' ')' timed out."
            }
            return [System.Text.Encoding]::UTF8.GetBytes("")
        }
        
        if ($env:RAIDSTAT_DEBUG -eq 'y') {
            Write-Host "Command '$ExecPath $($Arguments -join ' ')' output is:"
            Write-Host "'''"
            Write-Host $output
            Write-Host "'''"
            if ($error) {
                Write-Host "Error output:"
                Write-Host "'''"
                Write-Host $error
                Write-Host "'''"
            }
            Write-Host "Exit code: $($process.ExitCode)"
        }
        
        # Если есть вывод, возвращаем его
        if (![string]::IsNullOrWhiteSpace($output)) {
            return [System.Text.Encoding]::UTF8.GetBytes($output)
        }
        else {
            return [System.Text.Encoding]::UTF8.GetBytes("")
        }
    }
    catch {
        if ($env:RAIDSTAT_DEBUG -eq 'y') {
            Write-Host "Exception in Get-CommandOutput: $($_.Exception.Message)"
        }
        return $null
    }
}

# Функция для получения данных из регулярного выражения (первая группа)
function Get-RegexpSubmatch {
    param(
        [byte[]]$Buffer,
        [string]$Pattern
    )
    
    if ($null -eq $Buffer -or $Buffer.Length -eq 0) {
        return $null
    }
    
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
    
    if ($null -eq $Buffer -or $Buffer.Length -eq 0) {
        return @()
    }
    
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

# Функция для получения значения поля из вывода
function Get-FieldValue {
    param(
        [string]$InputString,
        [string]$FieldName
    )
    
    $pattern = "$FieldName[:\s]+(.*?)[`r`n]"
    $match = [regex]::Match($InputString, $pattern)
    if ($match.Success) {
        return $match.Groups[1].Value.Trim()
    }
    return $null
}

# Функция для разделения вывода на секции
function Split-IntoSections {
    param(
        [string]$InputString,
        [string]$SectionHeader
    )
    
    $sections = @()
    $pattern = "(?s)($SectionHeader.*?)(?=--\s*\w+\s+INFORMATION--|\Z)"
    $matches = [regex]::Matches($InputString, $pattern)
    
    foreach ($match in $matches) {
        if ($match.Success) {
            $sections += $match.Groups[1].Value.Trim()
        }
    }
    
    return $sections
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

# --- Функции для получения ID ---

# Функция для получения ID контроллеров
function Get-ControllersIDs {
    param([string]$ExecPath)
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--controller')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        return @("0")
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # В выводе Intel может быть несколько секций контроллеров
    $controllerIDs = @()
    if ($controllerSections.Count -gt 0) {
        # Для каждого контроллера пытаемся найти ID и проверить имя
        for ($i = 0; $i -lt $controllerSections.Count; $i++) {
            $section = $controllerSections[$i]
            
            # Проверяем, содержит ли секция "Unknown Controller"
            if ($section -match 'Name:\s*(.+)') {
                $controllerName = $matches[1].Trim()
                
                # Пропускаем неизвестные контроллеры
                if ($controllerName -ne "Unknown Controller") {
                    $controllerIDs += $i.ToString()
                }
            }
        }
    } else {
        $controllerIDs = @("0")
    }
    
    # Если все контроллеры отфильтрованы, возвращаем "0" для обратной совместимости
    if ($controllerIDs.Count -eq 0) {
        return @("0")
    }
    
    return $controllerIDs
}

# Функция для получения ID логических дисков (Volumes)
function Get-LogicalDrivesIDs {
    param(
        [string]$ExecPath,
        [string]$ControllerID
    )
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--volume')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        return @()
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Разделяем на секции томов
    $volumeSections = Split-IntoSections -InputString $output -SectionHeader "--VOLUME INFORMATION--"
    
    $volumeNames = @()
    foreach ($section in $volumeSections) {
        $name = Get-FieldValue -InputString $section -FieldName "Name"
        if ($name) {
            $volumeNames += $name
        }
    }
    
    return $volumeNames
}

# Функция для получения ID физических дисков
function Get-PhysicalDrivesIDs {
    param(
        [string]$ExecPath,
        [string]$ControllerID
    )
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--disk')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        return @()
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Ищем все ID дисков в формате "ID:                0-0-0-0"
    $diskIDs = Get-RegexpAllSubmatch -Buffer $outputBytes -Pattern 'ID:\s+(\d+-\d+-\d+-\d+)'
    
    return $diskIDs
}

# Функция для получения детальной информации о контроллере
function Get-ControllerInfo {
    param(
        [string]$ExecPath,
        [string]$ControllerID
    )
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--controller')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        return @{
            Model = "Unknown"
            Serial = "Unknown"
            Firmware = "Unknown"
            PDCount = 0
            LDCount = 0
        }
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Разделяем на секции контроллеров
    $controllerSections = Split-IntoSections -InputString $output -SectionHeader "--CONTROLLER INFORMATION--"
    
    $model = "Unknown"
    if ($controllerSections.Count -gt $ControllerID) {
        $section = $controllerSections[$ControllerID]
        $model = Get-FieldValue -InputString $section -FieldName "Name"
        if (-not $model) { $model = "Unknown" }
    }
    
    # Получаем количество дисков и томов
    $pdCount = (Get-PhysicalDrivesIDs -ExecPath $ExecPath -ControllerID $ControllerID).Count
    $ldCount = (Get-LogicalDrivesIDs -ExecPath $ExecPath -ControllerID $ControllerID).Count
    
    return @{
        Model = $model
        Serial = "N/A"  # Intel RSTe не показывает серийный номер контроллера
        Firmware = "N/A" # Intel RSTe не показывает версию прошивки контроллера
        PDCount = $pdCount
        LDCount = $ldCount
    }
}

# --- Функции для получения статуса ---

# Функция для получения статуса контроллера
function Get-ControllerStatus {
    param(
        [string]$ExecPath,
        [string]$ControllerID,
        [int]$Indent = 0
    )
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--controller')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        $data = @{
            status = "Unknown"
            model = "Unknown"
        }
        $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
        $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
        return $jsonBytes
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Разделяем на секции контроллеров
    $controllerSections = Split-IntoSections -InputString $output -SectionHeader "--CONTROLLER INFORMATION--"
    
    $model = "Unknown"
    if ($controllerSections.Count -gt $ControllerID) {
        $section = $controllerSections[$ControllerID]
        $model = Get-FieldValue -InputString $section -FieldName "Name"
        if (-not $model) { $model = "Unknown" }
    }
    
    # Для Intel RSTe статус контроллера обычно не указывается, считаем Operational
    $data = @{
        status = "Operational"
        model = $model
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
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--volume')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        $data = @{
            status = "Unknown"
            size = "Unknown"
            raidlevel = "Unknown"
        }
        $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
        $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
        return $jsonBytes
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Разделяем на секции томов
    $volumeSections = Split-IntoSections -InputString $output -SectionHeader "--VOLUME INFORMATION--"
    
    $status = "Unknown"
    $size = "Unknown"
    $raidLevel = "Unknown"
    
    # Ищем нужный том по имени
    foreach ($section in $volumeSections) {
        $name = Get-FieldValue -InputString $section -FieldName "Name"
        if ($name -eq $DeviceID) {
            $status = Get-FieldValue -InputString $section -FieldName "State"
            $size = Get-FieldValue -InputString $section -FieldName "Size"
            $raidLevelRaw = Get-FieldValue -InputString $section -FieldName "Raid Level"
            if ($raidLevelRaw) {
                $raidLevel = "RAID " + $raidLevelRaw
            }
            break
        }
    }
    
    $data = @{
        status = $status
        size = $size
        raidlevel = $raidLevel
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
    
    $outputBytes = Get-CommandOutput -ExecPath $ExecPath -Arguments @('--information', '--disk')
    if ($null -eq $outputBytes -or $outputBytes.Length -eq 0) {
        $data = @{
            status = "Unknown"
            model = "Unknown"
            size = "Unknown"
            vendor = "Unknown"
        }
        $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
        $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
        return $jsonBytes
    }
    
    $output = [System.Text.Encoding]::UTF8.GetString($outputBytes)
    
    # Разделяем вывод на отдельные записи дисков
    # Каждая запись начинается с "ID:"
    $diskPattern = "(?s)ID:\s+$DeviceID.*?(?=ID:|\Z)"
    $diskMatch = [regex]::Match($output, $diskPattern)
    
    $status = "Unknown"
    $model = "Unknown"
    $size = "Unknown"
    $vendor = "Unknown"
    $serial = "Unknown"
    
    if ($diskMatch.Success) {
        $diskBlock = $diskMatch.Value
        
        $status = Get-FieldValue -InputString $diskBlock -FieldName "State"
        $model = Get-FieldValue -InputString $diskBlock -FieldName "Model"
        $size = Get-FieldValue -InputString $diskBlock -FieldName "Size"
        $serial = Get-FieldValue -InputString $diskBlock -FieldName "Serial Number"
        
        # Vendor можно попробовать получить из Model или оставить пустым
        if ($model -match '^(Intel|INTEL|Hitachi|HGST|Seagate|ST|WD|Western Digital)') {
            $vendor = $matches[1]
        }
    }
    
    $data = @{
        status = $status
        model = $model
        size = $size
        vendor = $vendor
        serial = $serial
    }
    
    $jsonBytes = ConvertTo-JSONData -Data $data -Indent $Indent
    $jsonBytes += [System.Text.Encoding]::UTF8.GetBytes("`n")
    return $jsonBytes
}

# Экспортируем функции
Export-ModuleMember -Function Get-ControllersIDs, Get-LogicalDrivesIDs, Get-PhysicalDrivesIDs, Get-ControllerStatus, Get-LDStatus, Get-PDStatus, Get-ControllerInfo