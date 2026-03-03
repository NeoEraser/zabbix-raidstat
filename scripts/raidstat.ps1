# raidstat.ps1 - Главный скрипт для работы с RAID контроллерами

param(
    [Parameter(Mandatory=$true)]
    [string]$Vendor,
    
    [Parameter(Mandatory=$false)]
    [ValidateSet("ct", "ld", "pd")]
    [string]$Discovery,
    
    [Parameter(Mandatory=$false)]
    [string]$Status,
    
    [Parameter(Mandatory=$false)]
    [int]$Indent = 0,
    
    [switch]$Help
)

# Константы
$global:ConfigFile = "config.json"
$global:ScriptPath = Split-Path -Parent $MyInvocation.MyCommand.Path
$global:ConfigPath = Join-Path $global:ScriptPath $global:ConfigFile

# Глобальные переменные
$global:ToolVendor = $null
$global:ToolBinary = $null
$global:Operation = $null
$global:ArgOption = $null
$global:ControllerID = $null
$global:DeviceID = $null
$global:IndentLevel = $Indent

# Функция для преобразования в JSON
function ConvertTo-JSONData {
    param(
        [object]$Data,
        [int]$Indent = 0
    )
    
    try {
        if ($Indent -gt 0) {
            # Создаем JSON с отступами
            $JSON = $Data | ConvertTo-Json -Depth 10
            
            # Добавляем отступы вручную
            $indentStr = ' ' * $Indent
            $lines = $JSON -split "`r`n|`n"
            $indentedLines = @()
            
            foreach ($line in $lines) {
                if ($line.Trim().Length -gt 0) {
                    $indentedLines += $indentStr + $line
                }
                else {
                    $indentedLines += $line
                }
            }
            
            $JSON = $indentedLines -join "`n"
        }
        else {
            $JSON = $Data | ConvertTo-Json -Depth 10 -Compress
        }
        
        return [System.Text.Encoding]::UTF8.GetBytes($JSON)
    }
    catch {
        Write-Error "Error marshalling JSON: $($_.Exception.Message)"
        exit 1
    }
}

# Функция для загрузки конфигурации
function Load-Configuration {
    try {
        if (-not (Test-Path $global:ConfigPath)) {
            Write-Error "Config file not found: $global:ConfigPath"
            exit 1
        }
        
        $configData = Get-Content $global:ConfigPath -Raw | ConvertFrom-Json
        return $configData
    }
    catch {
        Write-Error "Error loading config file: $($_.Exception.Message)"
        exit 1
    }
}

# Функция для отображения помощи
function Show-Help {
    $programName = Split-Path -Leaf $MyInvocation.ScriptName
    $vendors = ($global:Config.vendors.PSObject.Properties.Name) -join " | "
    
    $helpText = @"
NAME:
    programName - Parse RAID vendor tool output and format it as JSON

USAGE:
    programName -Vendor <VENDOR> [-Discovery <ct|ld|pd>] [-Status <OPTION>] [-Indent <INT>] [-Help]

PARAMETERS:
    -Vendor <VENDOR>     RAID tool vendor, one of: vendors
    -Discovery <OPTION>  Discovery option: ct | ld | pd
    -Status <OPTION>     Status option format:
                         - ct,<CONTROLLER_ID>
                         - ld,<CONTROLLER_ID>,<LD_ID>
                         - pd,<CONTROLLER_ID>,<PD_ID>
    -Indent <INT>       Indent JSON output level [default: 0]
    -Help               Show this help screen

EXAMPLES:
    # Discovery
    programName -Vendor hp -Discovery pd
    programName -Vendor hp -Discovery ld
    
    # Status
    programName -Vendor hp -Status "ct,0"
    programName -Vendor hp -Status "ld,0,1"
    programName -Vendor hp -Status "pd,0,1I:3:5"
"@
    Write-Host $helpText
}

# Инициализация и парсинг аргументов
function Initialize-RaidStat {
    # Загружаем конфигурацию
    $global:Config = Load-Configuration
    
    # Получаем список вендоров
    $vendors = $global:Config.vendors.PSObject.Properties.Name
    
    # Проверяем помощь
    if ($Help) {
        Show-Help
        exit 0
    }
    
    # Проверяем, что передан хотя бы один из параметров Discovery или Status
    if (-not $Discovery -and -not $Status) {
        Write-Error "Either -Discovery or -Status parameter is required."
        Show-Help
        exit 1
    }
    
    $global:ToolVendor = $Vendor
    
    # Определяем операцию
    if ($Discovery) {
        $global:Operation = "Discovery"
        $global:ArgOption = $Discovery
    }
    elseif ($Status) {
        $global:Operation = "Status"
        $global:ArgOption = $Status
    }
    
    # Проверяем корректность вендора
    if ($global:ToolVendor -notin $vendors) {
        Write-Error "Vendors must be one of '$($vendors -join " | ")' (ex.: -v adaptec), got '$global:ToolVendor'."
        Show-Help
        exit 1
    }
    
    # Получаем путь к бинарнику из конфига
    $global:ToolBinary = $global:Config.vendors.$($global:ToolVendor)
    
    # Парсим опцию статуса если нужно
    if ($global:Operation -eq "Status") {
        Parse-StatusOption -Option $global:ArgOption
    }
    else {
        # Проверяем опцию discovery
        $validDiscoveryOptions = @("ct", "ld", "pd")
        if ($global:ArgOption -notin $validDiscoveryOptions) {
            Write-Error "Discovery option must be one of '$($validDiscoveryOptions -join " | ")', got '$global:ArgOption'."
            Show-Help
            exit 1
        }
    }
}

# Парсинг опции статуса
function Parse-StatusOption {
    param([string]$Option)
    
    $parts = $Option.Split(',')
    $cmd = $parts[0]
    
    # Проверяем базовую команду
    $validCommands = @{
        "ct" = 2  # controller: нужно 2 параметра (ct,id)
        "ld" = 3  # logical drive: нужно 3 параметра (ld,ct_id,ld_id)
        "pd" = 3  # physical drive: нужно 3 параметра (pd,ct_id,pd_id)
    }
    
    if (-not $validCommands.ContainsKey($cmd)) {
        Write-Error "Status option must be one of 'ct,<ID> | ld,<ID>,<LD> | pd,<ID>,<PD>', got '$Option'."
        Show-Help
        exit 1
    }
    
    $expectedLength = $validCommands[$cmd]
    
    # Проверяем количество параметров
    if ($parts.Length -ne $expectedLength) {
        Write-Error "Invalid status option format. Expected $expectedLength parameters, got $($parts.Length)."
        Show-Help
        exit 1
    }
    
    $global:ArgOption = $cmd
    $global:ControllerID = $parts[1]
    
    if ($parts.Length -eq 3) {
        $global:DeviceID = $parts[2]
    }
}

# Функции для работы с плагинами
function Import-Plugin {
    param([string]$VendorName)
    
    $pluginPath = Join-Path $global:ScriptPath "$VendorName.ps1"
    
    if (-not (Test-Path $pluginPath)) {
        Write-Error "Error opening plugin '$pluginPath': Plugin not found"
        exit 1
    }
    
    try {
        # Импортируем файл плагина как модуль
        $pluginScript = Get-Content $pluginPath -Raw
        $scriptBlock = [ScriptBlock]::Create($pluginScript)
        $module = New-Module -Name "$VendorName`_$([Guid]::NewGuid())" -ScriptBlock $scriptBlock -Function @(
            'Get-ControllersIDs',
            'Get-LogicalDrivesIDs', 
            'Get-PhysicalDrivesIDs',
            'Get-ControllerStatus',
            'Get-LDStatus',
            'Get-PDStatus'
        )
        
        Import-Module $module -Global -Force
        return $module
    }
    catch {
        Write-Error "Error loading plugin '$VendorName': $($_.Exception.Message)"
        exit 1
    }
}

# Функции discovery
function Discover-Controllers {
    Write-Debug "Discovering controllers..."
    
    # Получаем ID всех контроллеров
    $controllersIDs = Get-ControllersIDs -ExecPath $global:ToolBinary
    
    $elements = @()
    foreach ($ctID in $controllersIDs) {
        # Получаем дополнительную информацию о контроллере для более детального discovery
        try {
            $controllerInfo = Get-ControllerInfo -ExecPath $global:ToolBinary -ControllerID $ctID
            
            $element = @{
                '{#CT_ID}' = $ctID
                '{#CT_MODEL}' = $controllerInfo.Model
                '{#CT_SERIAL}' = $controllerInfo.Serial
                '{#CT_FIRMWARE}' = $controllerInfo.Firmware
            }
            
            # Добавляем информацию о количестве дисков если доступно
            if ($controllerInfo.PDCount) {
                $element['{#CT_PD_COUNT}'] = $controllerInfo.PDCount
            }
            if ($controllerInfo.LDCount) {
                $element['{#CT_LD_COUNT}'] = $controllerInfo.LDCount
            }
            
            $elements += $element
        }
        catch {
            # Если не удалось получить доп. информацию, добавляем только ID
            Write-Debug "Could not get detailed info for controller $ctID : $_"
            $elements += @{
                '{#CT_ID}' = $ctID
            }
        }
    }
    
    $reply = @{
        data = $elements
    }
    
    $json = ConvertTo-JSONData -Data $reply -Indent $global:IndentLevel
    $json += [System.Text.Encoding]::UTF8.GetBytes("`n")
    [System.Console]::OpenStandardOutput().Write($json, 0, $json.Length)
}

function Discover-LogicalDrives {
    Write-Debug "Discovering logical drives..."
    
    $controllersIDs = Get-ControllersIDs -ExecPath $global:ToolBinary
    
    $elements = @()
    foreach ($ctID in $controllersIDs) {
        $logicalDrivesIDs = Get-LogicalDrivesIDs -ExecPath $global:ToolBinary -ControllerID $ctID
        foreach ($ldID in $logicalDrivesIDs) {
            $elements += @{
                '{#CT_ID}' = $ctID
                '{#LD_ID}' = $ldID
            }
        }
    }
    
    $reply = @{
        data = $elements
    }
    
    $json = ConvertTo-JSONData -Data $reply -Indent $global:IndentLevel
    $json += [System.Text.Encoding]::UTF8.GetBytes("`n")
    [System.Console]::OpenStandardOutput().Write($json, 0, $json.Length)
}

function Discover-PhysicalDrives {
    Write-Debug "Discovering physical drives..."
    
    $controllersIDs = Get-ControllersIDs -ExecPath $global:ToolBinary
    
    $elements = @()
    foreach ($ctID in $controllersIDs) {
        $physicalDrivesIDs = Get-PhysicalDrivesIDs -ExecPath $global:ToolBinary -ControllerID $ctID
        foreach ($pdID in $physicalDrivesIDs) {
            $elements += @{
                '{#CT_ID}' = $ctID
                '{#PD_ID}' = $pdID
            }
        }
    }
    
    $reply = @{
        data = $elements
    }
    
    $json = ConvertTo-JSONData -Data $reply -Indent $global:IndentLevel
    $json += [System.Text.Encoding]::UTF8.GetBytes("`n")
    [System.Console]::OpenStandardOutput().Write($json, 0, $json.Length)
}

# Функции получения статуса
function Get-ControllerStatusJson {
    param([string]$ControllerID)
    
    Write-Debug "Getting controller status for ID: $ControllerID"
    $result = Get-ControllerStatus -ExecPath $global:ToolBinary -ControllerID $ControllerID -Indent $global:IndentLevel
    [System.Console]::OpenStandardOutput().Write($result, 0, $result.Length)
}

function Get-LDStatusJson {
    param(
        [string]$ControllerID,
        [string]$DeviceID
    )
    
    Write-Debug "Getting logical drive status for controller: $ControllerID, LD: $DeviceID"
    $result = Get-LDStatus -ExecPath $global:ToolBinary -ControllerID $ControllerID -DeviceID $DeviceID -Indent $global:IndentLevel
    [System.Console]::OpenStandardOutput().Write($result, 0, $result.Length)
}

function Get-PDStatusJson {
    param(
        [string]$ControllerID,
        [string]$DeviceID
    )
    
    Write-Debug "Getting physical drive status for controller: $ControllerID, PD: $DeviceID"
    $result = Get-PDStatus -ExecPath $global:ToolBinary -ControllerID $ControllerID -DeviceID $DeviceID -Indent $global:IndentLevel
    [System.Console]::OpenStandardOutput().Write($result, 0, $result.Length)
}

# Главная функция
function Main {
    # Инициализация
    Initialize-RaidStat
    
    # Загружаем плагин для вендора
    $plugin = Import-Plugin -VendorName $global:ToolVendor
    
    # Выполняем соответствующую операцию
    switch ($global:ArgOption) {
        "ct" {
            switch ($global:Operation) {
                "Discovery" { Discover-Controllers }
                "Status" { Get-ControllerStatusJson -ControllerID $global:ControllerID }
            }
            break
        }
        "ld" {
            switch ($global:Operation) {
                "Discovery" { Discover-LogicalDrives }
                "Status" { Get-LDStatusJson -ControllerID $global:ControllerID -DeviceID $global:DeviceID }
            }
            break
        }
        "pd" {
            switch ($global:Operation) {
                "Discovery" { Discover-PhysicalDrives }
                "Status" { Get-PDStatusJson -ControllerID $global:ControllerID -DeviceID $global:DeviceID }
            }
            break
        }
    }
}

# Точка входа - запуск главной функции
Main