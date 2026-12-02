param (
    [Parameter(Mandatory)]
    [string] $XmlFilePath,
    [Parameter(Mandatory)]
    [PScredential] $CvCred,
    [Parameter(Mandatory)]
    [string] $CvServer,
    [string] $RestorePath = "T:\Commvault"
)

#get full path
$fullXmlFilePath = Resolve-Path $XmlFilePath

#get only dir name
$leafXmlFilePath = Split-Path -Path $XmlFilePath -Leaf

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

# Removed attempt to count backed up and restored files
# Get XML Files in $fullXmlFilePath
# $files = Get-ChildItem -Path $fullXmlFilePath -Filter *.xml -File -Recurse
# Write-Host "XML File Path: $fullXmlFilePath" | Tee-Object -FilePath $globalLogFile -Append

# # Get backup start and end times from XML
# foreach ($file in $files) {

#     # Load the XML file
#     [xml] $xml = Get-Content -Path $file.fullname

#     # Extract dates and times
#     $cvDateformat = "yyyy-MM-dd HH:mm:ss"
#     $backupStartString = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.browseOption.timeRange.fromTimeValue
#     Write-Host $backupStartString
#     $backupStart = [datetime]::ParseExact($backupStartString, $cvDateformat, $null)
#     Write-Host $backupStart
#     $backupStartDate = ([datetime] $backupStart).ToString("MM/dd/yy")
#     Write-Host $backupStartDate
#     $backupStartTime = ([datetime] $backupStart).ToString("HH:mm:ss")
#     Write-Host $backupStartTime
#     $backupEndString = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.browseOption.timeRange.toTimeValue
#     Write-Host $backupEndString
#     $backupEnd = [datetime]::ParseExact($backupEndString, $cvDateformat, $null)
#     Write-Host $backupEnd
#     $backupEndDate = ([datetime] $backupEnd).ToString("MM/dd/yy")
#     Write-Host $backupEndDate
#     $backupEndTime = ([datetime] $backupEnd).ToString("HH:mm:ss")
#     Write-Host $backupEndTime

#     # Get the restore Destination Path
#     $restorePath = $xml.TMMsg_CreateTaskReq.taskInfo.subTasks.options.restoreOptions.destination.destPath
#     Write-Host $restorePath
# }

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
    throw "User Login Failed"
}

# Export Job Info
# Write-Host "Getting job information for all jobs for date range starting $leafXmlFilePath"
# $jobHistoryFile = Join-Path -Path $fullXmlFilePath -ChildPath "jobhistory.xml"
# qoperation execscript -sn QS_DataProtectionJobSummary -si "2020/05/01 06:00:00" -si "2020/06/01 06:00:00" -format xml -file $jobHistoryFile

# # Load Job Info
# [xml] $jobHistory = Get-Content $jobHistoryFile
# Write-Host "Loaded job information for $($jobHistory.ExecScriptOutput.FieldValue.Count) jobs"

# Import restore jobs
$restoreJobs = Import-Csv -Path $restoreJobCsv

# Get status of restore jobs
$restoreJobStatus = foreach ($job in $restoreJobs) {

    Write-Host "Getting job status of job $($job.jobId) for $($job.$backupsetName) on $($job.$clientName) for date range starting $($job.$cvDate)" | Tee-Object -FilePath $globalLogFile
    [xml] $jobStatus = try {
        qlist job -j $job.jobId -co iosprdc -format xml | Tee-Object -FilePath $globalLogFile -Append
        
        if ($lastexitcode -ne 0) {
            $errors = $errors -join "`n"
        } else {
            # Get sum of Protected Objects from backup period, might not be correct math
            # $jhc = $jobHistory.ExecScriptOutput.FieldValue | Where-Object {$_.Start_Date -ge $backupStartDate -and $_.Start_Time -ge $backupStartTime -and $_.End_Date -le $backupEndDate -and $_.End_Time -le $backupEndTime} | Measure-Object -Property protected_objects -sum -max
            # get restored item count (deferred)
            # $jrc = (Get-ChildItem "C:\Program Files\Commvault\ContentStore\iDataAgent\JobResults\CV_JobResults\2\0\$jobID" | Where-Object {$_.Extension -eq ''}| Get-Content | Measure-Object -Line).Lines

            [PSCustomObject]@{
                cvDate = $job.$cvDate
                clientName = $job.$clientName
                backupsetName = $job.$backupsetName
                jobId = $job.$jobId
                status = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.jobStatus
                completePercentage = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.completePercentage
                failureReason = $jobStatus.GalaxyUtilities_QgetJobsRespMsg.jobs.failureReasons.eventMsg
                # backupProtctedCount = $jhc
                # restoredFileCount = $jrc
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

# Create destination log directory if needed
New-Item -Path $(Join-Path -Path $RestorePath -ChildPath "Commvault-$leafXmlFilePath-restore") -ItemType Directory -Force| Tee-Object -FilePath $globalLogFile

# Copy all xml and log files to Restore Target location
Get-ChildItem $fullXmlFilePath -Depth 1 | Copy-Item -Destination $(Join-Path -Path $RestorePath -ChildPath "Commvault-$leafXmlFilePath-restore") -Force| Tee-Object -FilePath $globalLogFile

# Throw any errors
If ($errors) {
    Write-Host "The session included the following errors:`n"| Tee-Object -FilePath $globalLogFile
    throw "$errors `n"
}
