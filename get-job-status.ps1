param (
    [string] $XmlFilePath,
    [PScredential] $CvCred,
    [string] $CvServer
)

#get full path
$fullXmlFilePath = Resolve-Path $XmlFilePath


#Initialize Global Log File
$globalLogFile = Join-Path -Path $fullXmlFilePath -ChildPath "$(Split-Path $fullXmlFilePath -Leaf)-status-log.txt"
$null = New-Item -Path $globalLogFile -ItemType File -Force


Write-Host "Processing files in: $fullXmlFilePath" | Tee-Object -FilePath $globalLogFile -Append
Write-Host "Log file is: $globalLogFile" | Tee-Object -FilePath $globalLogFile -Append

# Create Job Status Tracking CSV
$restoreJobStatusCsv = Join-Path -Path $fullXmlFilePath -ChildPath restore-job-status.csv
Write-Host "Restore Job Status CSV is: $restoreJobStatusCsv" | Tee-Object -FilePath $globalLogFile -Append
$null | Set-Content -Path $restoreJobStatusCsv -Encoding UTF8

#get restore job csv file name
$restoreJobCsv = Join-Path -Path $fullXmlFilePath -ChildPath "restore-jobs.csv"
Write-Host "Restore Job CSV is: $restoreJobCsv" | Tee-Object -FilePath $globalLogFile -Append

# Get XML Files in $fullXmlFilePath
$files = Get-ChildItem -Path $fullXmlFilePath -Filter *.xml -File -Recurse
Write-Host "XML File Path: $fullXmlFilePath" | Tee-Object -FilePath $globalLogFile -Append

# Get backup start and end times from XML
foreach ($file in $files) {

    # Load the XML file
    [xml] $xml = Get-Content -Path $file.fullname

    # Extract dates and times
    [string] $backupStartString = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.browseOption.timeRange.fromTimeValue
    $backupStart = [datetime]::ParseExact($backupStartString, $cvDateformat, $null)
    $backupStartDate = ([datetime] $backupStart).ToString("MM-dd-yy")
    $backupStartTime = ([datetime] $backupStart).ToString("HH:mm:ss")
    $backupEndString = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.browseOption.timeRange.toTimeValue
    $backupEnd = [datetime]::ParseExact($backupEndString, $cvDateformat, $null)
    $backupEndDate = ([datetime] $backupEnd).ToString("MM-dd-yy")
    $backupEndTime = ([datetime] $backupEnd).ToString("HH:mm:ss")

    # Get the restore Destination Path
    $restorePath = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.destination.destPath
}

# Set Commvault Path
if (!$env:GALAXY_BASE) {
    $env:GALAXY_BASE = "C:\Program Files\Commvault\ContentStore\Base"
}
$env:Path += ";$env.GALAXY_BASE"

# Log into Commvault Server
try {
    & qlogin.exe -csn $CvServer -u $CvCred.UserName -clp $CvCred.GetNetworkCredential().Password | Tee-Object -FilePath $globalLogFile -Append
if ($lastexitcode -ne 0) {        
        $errors = $errors -join "`n"
    }
}
catch {
    write-error "$_" | Tee-Object -FilePath $globalLogFile -Append
}

# Export Job Info
Write-Host "Getting job information for all jobs for date range starting $cvDate"
$jobHistoryFile = Join-Path -Path $fullXmlFilePath -ChildPath "jobhistory.xml"
qoperation execscript -sn QS_DataProtectionJobSummary -si "2020/05/01 06:00:00" -si "2020/06/01 06:00:00" -format xml -file $jobHistoryFile

# Load Job Info
[xml] $jobHistory = Get-Content $jobHistoryFile
Write-Host "Loaded job information for $($jobHistory.ExecScriptOutput.FieldValue.Count) jobs"

# Import restore jobs
$restoreJobs = Import-Csv -Path $restoreJobCsv

# Get status of restore jobs
$restoreJobStatus = foreach ($job in $restoreJobs) {

    Write-Host "Getting job status of job $jobId for $backupsetName on $clientName for date range starting $cvDate" | Tee-Object -FilePath $globalLogFile
    [xml] $jobStatus = try {
        qlist job -j $job.jobId -co iosprdc -format xml | Tee-Object -FilePath $globalLogFile -Append
        
        if ($lastexitcode -ne 0) {
            $errors = $errors -join "`n"
        } else {
            # Get sum of Protected Objects from backup period, might not be correct math
            $jhc = $jobHistory.ExecScriptOutput.FieldValue | Where-Object {$_.Start_Date -ge $backupStartDate -and $_.Start_Time -ge $backupStartTime -and $_.End_Date -le $backupEndDate -and $_.End_Time -le $backupEndTime} | Measure-Object -Property protected_objects -sum -max
            # get restored item count
            $jrc = (Get-ChildItem "C:\Program Files\Commvault\ContentStore\iDataAgent\JobResults\CV_JobResults\2\0\$jobID" | Where-Object {$_.Extension -eq ''}| Get-Content | Measure-Object -Line).Lines

            $row = [PSCustomObject]@{
                cvDate = $cvDate
                clientName = $clientName
                backupsetName = $backupsetName
                jobId = $jobId
                status = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.jobStatus
                completePercentage = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.completePercentage
                failureReason = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.failureReasons.eventMsg
                backupProtctedCount = $jhc
                restoredFileCount = $jrc
                rubrikBackup = $null
            }

        }
    } catch {
        write-error "$_" | Tee-Object -FilePath $globalLogFile -Append
    }   

}
$restoreJobStatus | ConvertTo-Csv -NoTypeInformation | ForEach-Object { $_ -replace '"', '' } | Out-File -FilePath $restoreJobStatusCsv -Encoding utf8 -Append

# Logout from Commvault
try{
    & qlogout.exe | Tee-Object -FilePath $globalLogFile -Append
if ($lastexitcode -ne 0) {        
        $errors = $errors -join "`n"
    }
}
catch {
    write-error "$_" | Tee-Object -FilePath $globalLogFile -Append
}

# Copy all xml and log files to Restore Target location
Get-ChildItem $fullXmlFilePath -Depth 1 | Copy-Item -Destination $(Join-Path -Path $restorePath -ChildPath $backupStartDate.ToString().Replace("/","-")) -Force

# Throw any errors
If ($errors) {
    Write-Host "The session included the following errors:`n"
    throw "$errors `n"
}
