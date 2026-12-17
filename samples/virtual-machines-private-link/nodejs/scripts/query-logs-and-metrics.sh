#!/bin/bash
set -uo pipefail

# Usage: query-logs-and-metrics.sh
#
# Reads back what the Azure Monitor Agent of the three VMs sent to the sample's Log Analytics workspace, with the KQL
# queries of the README: the latest heartbeat of each VM, the Syslog events by VM and severity, the latest Syslog errors,
# the CPU time per minute, the available memory and the free space of the root file system. Set the same PREFIX and
# SUFFIX as the deployment, whichever method deployed it.
#
# First it writes a demo error event to the syslog of each VM with Run Command (logger -p user.err), so the query of
# the latest errors has something to show; SKIP_DEMO_EVENTS=1 leaves the VMs alone.
#
# On the emulator the records reach the workspace within seconds of being written. On Azure the first records arrive a
# few minutes after the agent's installation, and later ones a few minutes after they are written, so every query is
# retried until each VM has sent what it asks for: raise RETRY_COUNT if the agent was installed moments ago.

# Variables (the same defaults and environment overrides as deploy.sh)
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
LOG_ANALYTICS_WORKSPACE_NAME="${PREFIX}-log-analytics-${SUFFIX}"
VM_NAMES=("${PREFIX}-web-vm-1-${SUFFIX}" "${PREFIX}-web-vm-2-${SUFFIX}" "${PREFIX}-client-vm-${SUFFIX}")
DEMO_EVENT_TAG='private-link-demo'
SKIP_DEMO_EVENTS="${SKIP_DEMO_EVENTS:-0}"
RETRY_COUNT="${RETRY_COUNT:-40}"
SLEEP="${SLEEP:-15}"
EXIT_CODE=0

# Run a KQL query on the Log Analytics workspace and print the records it returns as a table, retrying until enough
# VMs have sent the records it reads
# $1: what the query reads
# $2: the KQL query
# $3: the JMESPath projection that names and orders the columns of the table
# $4: the number of VMs whose records must be there
# $5: the query that lists those VMs (the KQL query followed by "| distinct Computer" when not given)
query_workspace() {
	local description=$1
	local query=$2
	local columns=$3
	local minimum_vms=$4
	local readiness_query=${5:-"$query | distinct Computer"}
	local vms=''
	local attempt=1

	echo -e "\n$description:\n"
	while [ $attempt -le "$RETRY_COUNT" ]; do
		if vms=$(az monitor log-analytics query \
			--workspace "$WORKSPACE_ID" \
			--analytics-query "$readiness_query" \
			--query "length(@)" \
			--output tsv \
			--only-show-errors) && vms=${vms//$'\r'/} && [[ "$vms" -ge $minimum_vms ]]; then
			if ! az monitor log-analytics query \
				--workspace "$WORKSPACE_ID" \
				--analytics-query "$query" \
				--query "$columns" \
				--output table \
				--only-show-errors; then
				echo "ERROR: the [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace did not answer the query that shows the records"
				EXIT_CODE=1
			fi
			return 0
		fi
		if [ $attempt -lt "$RETRY_COUNT" ]; then
			echo "Attempt $attempt of $RETRY_COUNT: records of [${vms:-0}] of the [$minimum_vms] VMs expected so far. Waiting [$SLEEP] seconds before retry..."
			sleep "$SLEEP"
		fi
		attempt=$((attempt + 1))
	done

	echo "ERROR: the [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace had records of [${vms:-0}] of the [$minimum_vms] VMs expected after $RETRY_COUNT attempts."
	echo "On Azure the first records of a newly installed agent can take several minutes: run the script again later or raise RETRY_COUNT."
	EXIT_CODE=1
}

# az monitor log-analytics query comes from the log-analytics extension, which has only preview versions. Installed here
# rather than on first use, where the Azure CLI would ask for consent on a terminal.
if ! az extension show --name log-analytics --only-show-errors --output none &>/dev/null; then
	echo "Installing the [log-analytics] Azure CLI extension..."
	az extension add --name log-analytics --allow-preview true --only-show-errors
fi

WORKSPACE_ID=$(az monitor log-analytics workspace show \
	--workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query customerId \
	--output tsv \
	--only-show-errors | tr -d '\r')
if [[ -z "$WORKSPACE_ID" ]]; then
	echo "The [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace does not exist in the [$RESOURCE_GROUP_NAME] resource group; deploy the sample first. Exiting."
	exit 1
fi
echo "Querying the [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace (workspace id [$WORKSPACE_ID])..."

# A demo error event in the syslog of each VM, with the facility user and the severity err that the data collection
# rule collects
# The query of the latest errors waits for this run's demo events, not for those of an earlier run: one minute before
# now, a margin for the difference between this machine's clock and the VMs'
DEMO_EVENTS_SINCE=$(date -u -d '-1 minute' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)
if [[ "$SKIP_DEMO_EVENTS" != "1" ]]; then
	for VM_NAME in "${VM_NAMES[@]}"; do
		echo "Writing a demo error event to the syslog of the [$VM_NAME] virtual machine with Run Command..."
		if ! az vm run-command invoke \
			--name "$VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--command-id RunShellScript \
			--scripts "logger -p user.err -t $DEMO_EVENT_TAG \"Demo error event written by query-logs-and-metrics.sh on \$(hostname)\"" \
			--only-show-errors \
			--output none; then
			echo "ERROR: Run Command failed on the [$VM_NAME] virtual machine"
			EXIT_CODE=1
		fi
	done
fi

VM_COUNT=${#VM_NAMES[@]}
if [[ "$SKIP_DEMO_EVENTS" == "1" ]]; then
	ERRORS_MINIMUM_VMS=1
	ERRORS_READINESS_QUERY=''
else
	ERRORS_MINIMUM_VMS=$VM_COUNT
	ERRORS_READINESS_QUERY="Syslog | where TimeGenerated >= datetime($DEMO_EVENTS_SINCE) and ProcessName == \"$DEMO_EVENT_TAG\" | distinct Computer"
fi

query_workspace "The latest heartbeat of each VM (Heartbeat)" \
	'Heartbeat
| summarize arg_max(TimeGenerated, *) by Computer
| project TimeGenerated, Computer, Category, OSType, OSName, OSMajorVersion, Version, ComputerIP
| order by Computer asc' \
	'[].{TimeGenerated:TimeGenerated, Computer:Computer, Category:Category, OSType:OSType, OSName:OSName, OSMajorVersion:OSMajorVersion, Version:Version, ComputerIP:ComputerIP}' \
	"$VM_COUNT"

query_workspace "Syslog events of the last hour by VM and severity (Syslog)" \
	'Syslog
| where TimeGenerated > ago(1h)
| summarize Events = count() by Computer, SeverityLevel
| order by Computer asc, Events desc' \
	'[].{Computer:Computer, SeverityLevel:SeverityLevel, Events:Events}' \
	"$VM_COUNT"

query_workspace "The latest Syslog errors (Syslog)" \
	'Syslog
| where SeverityLevel in ("emergency", "alert", "critical", "error")
| top 10 by TimeGenerated desc
| project TimeGenerated, Computer, Facility, SeverityLevel, ProcessName, SyslogMessage' \
	'[].{TimeGenerated:TimeGenerated, Computer:Computer, Facility:Facility, SeverityLevel:SeverityLevel, ProcessName:ProcessName, SyslogMessage:SyslogMessage}' \
	"$ERRORS_MINIMUM_VMS" \
	"$ERRORS_READINESS_QUERY"

query_workspace "CPU time per minute of each VM over the last 5 minutes (Perf, Processor, % Processor Time)" \
	'Perf
| where TimeGenerated > ago(5m)
| where ObjectName == "Processor" and CounterName == "% Processor Time" and InstanceName == "total"
| summarize CpuPercent = round(avg(CounterValue), 2) by Computer, bin(TimeGenerated, 1m)
| order by Computer asc, TimeGenerated asc' \
	'[].{TimeGenerated:TimeGenerated, Computer:Computer, CpuPercent:CpuPercent}' \
	"$VM_COUNT"

query_workspace "The latest available memory of each VM (Perf, Memory, Available MBytes Memory)" \
	'Perf
| where ObjectName == "Memory" and CounterName == "Available MBytes Memory"
| summarize arg_max(TimeGenerated, CounterValue) by Computer
| project TimeGenerated, Computer, AvailableMBytes = round(CounterValue, 0)
| order by Computer asc' \
	'[].{TimeGenerated:TimeGenerated, Computer:Computer, AvailableMBytes:AvailableMBytes}' \
	"$VM_COUNT"

query_workspace "The latest free space of each VM's root file system (Perf, Logical Disk, % Free Space)" \
	'Perf
| where ObjectName == "Logical Disk" and CounterName == "% Free Space" and InstanceName == "/"
| summarize arg_max(TimeGenerated, CounterValue) by Computer
| project TimeGenerated, Computer, FreeSpacePercent = round(CounterValue, 1)
| order by Computer asc' \
	'[].{TimeGenerated:TimeGenerated, Computer:Computer, FreeSpacePercent:FreeSpacePercent}' \
	"$VM_COUNT"

if [[ $EXIT_CODE -ne 0 ]]; then
	echo -e "\nSome queries did not return the records expected"
	exit $EXIT_CODE
fi
echo -e "\nEvery query returned the records of the three VMs"
