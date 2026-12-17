#!/bin/bash
set -euo pipefail

# Calls the application the way a consumer does: from the client VM, through Azure Bastion. On the client VM the
# application's name resolves, through the private DNS zone, to the private endpoint's address, and every request goes
# through Private Link to the Application Gateway or the load balancer and on to one of the two web VMs, which answers
# with its own name. The script retries until both web VMs have answered: they install nginx and Node.js at their first
# boot, and the gateway's or the load balancer's health probe needs a round to find them healthy.
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
WEB_VM_NAMES=("${PREFIX}-web-vm-1-${SUFFIX}" "${PREFIX}-web-vm-2-${SUFFIX}")
CLIENT_VM_NAME="${PREFIX}-client-vm-${SUFFIX}"
BASTION_NAME="${PREFIX}-bastion-${SUFFIX}"
PRIVATE_ENDPOINT_NAME="${PREFIX}-private-endpoint-${SUFFIX}"
PRIVATE_DNS_ZONE_NAME="${PREFIX}.internal"
PRIVATE_DNS_RECORD_NAME='app'
APPLICATION_HOST="${PRIVATE_DNS_RECORD_NAME}.${PRIVATE_DNS_ZONE_NAME}"
ADMIN_USERNAME='azureuser'
REQUEST_COUNT="${REQUEST_COUNT:-10}"
CALL_ATTEMPTS="${CALL_ATTEMPTS:-40}"
CALL_RETRY_SLEEP="${CALL_RETRY_SLEEP:-15}"
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SSH_KEY_FILE="$CURRENT_DIR/../keys/${PREFIX}-${SUFFIX}-id_ed25519"

# On Windows, Git Bash and MSYS2 shells pass a path such as /tmp/... unconverted to Windows programs
# (az, curl, jq, python, docker) when MSYS_NO_PATHCONV=1 is set, as the README asks. cygpath, which
# those shells provide, returns the C:/... form those programs can open; elsewhere the path is unchanged.
native_path() {
	if command -v cygpath >/dev/null 2>&1; then
		cygpath -m "$1"
	else
		echo "$1"
	fi
}

if [[ ! -f "$SSH_KEY_FILE" ]]; then
	echo "The SSH private key [$SSH_KEY_FILE] does not exist; deploy the sample first. Exiting."
	exit 1
fi

# On Windows, az network bastion ssh runs the Windows OpenSSH client, which ignores a private key that other users can
# read ("UNPROTECTED PRIVATE KEY FILE"). A key written by Git Bash or MSYS2 inherits the folder's permissions, which
# usually include BUILTIN\Users, so the script removes the inherited permissions and grants the key to the current
# user alone, named with its domain (the machine, or AzureAD on an Entra-joined machine). MSYS2_ARG_CONV_EXCL stops
# these shells from rewriting icacls' /options as paths when MSYS_NO_PATHCONV is not set. icacls exists only on Windows.
if command -v icacls >/dev/null 2>&1; then
	if ! MSYS2_ARG_CONV_EXCL='*' icacls "$(native_path "$SSH_KEY_FILE")" /inheritance:r /grant:r "${USERDOMAIN:+$USERDOMAIN\\}${USERNAME:-$(whoami)}:F" >/dev/null; then
		echo "Failed to restrict the permissions of the SSH private key [$SSH_KEY_FILE] to the current user. Exiting."
		exit 1
	fi
fi

# az network bastion ssh comes from the bastion extension, which uses the ssh extension
for EXTENSION_NAME in bastion ssh; do
	if ! az extension show --name "$EXTENSION_NAME" --only-show-errors --output none &>/dev/null; then
		echo "Installing the [$EXTENSION_NAME] Azure CLI extension..."
		az extension add --name "$EXTENSION_NAME" --only-show-errors
	fi
done

CLIENT_VM_ID=$(az vm show \
	--name "$CLIENT_VM_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors)
PRIVATE_ENDPOINT_NIC_ID=$(az network private-endpoint show \
	--name "$PRIVATE_ENDPOINT_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query "networkInterfaces[0].id" \
	--output tsv \
	--only-show-errors)
PRIVATE_ENDPOINT_IP=$(az network nic show \
	--ids "$PRIVATE_ENDPOINT_NIC_ID" \
	--query "ipConfigurations[0].privateIPAddress" \
	--output tsv \
	--only-show-errors)
if [[ -z "$CLIENT_VM_ID" || -z "$PRIVATE_ENDPOINT_IP" ]]; then
	echo "Failed to retrieve the client VM or the private endpoint's address; deploy the sample first. Exiting."
	exit 1
fi

# What runs on the client VM: the address dig resolves the name to (the last line of its short answer, the A record),
# then the requests, one line each. dig comes from bind9-dnsutils, which the client VM's cloud-init makes sure of.
REMOTE_COMMAND="echo resolved:\$(dig +short $APPLICATION_HOST | tail -n 1); for i in \$(seq 1 $REQUEST_COUNT); do echo response:\$(curl -s --max-time 5 http://$APPLICATION_HOST/); done"

for ((ATTEMPT = 1; ATTEMPT <= CALL_ATTEMPTS; ATTEMPT++)); do
	echo "Attempt $ATTEMPT of $CALL_ATTEMPTS: calling [http://$APPLICATION_HOST/] $REQUEST_COUNT times from the [$CLIENT_VM_NAME] virtual machine through the [$BASTION_NAME] bastion host..."
	# The bastion extension exits 0 whatever ssh does, so the output decides. IdentitiesOnly: ssh would offer an agent's
	# keys before the one given here. A fresh client VM has a host key ssh has never seen, which is not kept. -4: the
	# extension points ssh at localhost and its tunnel listens on IPv4 alone, while Windows resolves localhost to ::1
	# first, where the connection is refused.
	OUTPUT=$(az network bastion ssh \
		--name "$BASTION_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--target-resource-id "$CLIENT_VM_ID" \
		--auth-type ssh-key \
		--username "$ADMIN_USERNAME" \
		--ssh-key "$(native_path "$SSH_KEY_FILE")" \
		--only-show-errors \
		-- -4 -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=no \
		-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$REMOTE_COMMAND" 2>&1 | tr -d '\r' || true)

	# No pipe into head or grep -q: under pipefail, a reader that stops early can fail the pipeline with SIGPIPE
	RESOLVED_IP=$(sed -n '/^resolved:/{s/^resolved://p;q;}' <<<"$OUTPUT")
	ANSWERED=0
	for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
		if grep -q "^response:.*\"hostname\":\"$WEB_VM_NAME\"" <<<"$OUTPUT"; then
			ANSWERED=$((ANSWERED + 1))
		fi
	done

	if [[ "$RESOLVED_IP" == "$PRIVATE_ENDPOINT_IP" && $ANSWERED -eq ${#WEB_VM_NAMES[@]} ]]; then
		echo "[$APPLICATION_HOST] resolves to the private endpoint's address [$PRIVATE_ENDPOINT_IP] on the client VM"
		echo "Responses:"
		echo "$OUTPUT" | sed -n 's/^response://p'
		echo "Both web VMs answered through Private Link"
		exit 0
	fi

	echo "Resolved to [${RESOLVED_IP:-nothing}], $ANSWERED of ${#WEB_VM_NAMES[@]} web VMs answered:"
	echo "$OUTPUT" | sed -n 's/^response://p' | sort | uniq -c || true
	if [[ $ATTEMPT -lt $CALL_ATTEMPTS ]]; then
		sleep "$CALL_RETRY_SLEEP"
	fi
done

echo "The application did not answer from both web VMs through Private Link. The last output was:"
echo "$OUTPUT"
exit 1
