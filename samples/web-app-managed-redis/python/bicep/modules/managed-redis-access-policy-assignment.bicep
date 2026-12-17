//********************************************
// Parameters
//********************************************
@description('Specifies the name of the Azure Managed Redis cluster whose database the access policy is assigned on.')
param clusterName string

@description('Specifies the name of the access policy to assign: default, the built-in policy that grants every command on every key, is the only one Azure Managed Redis offers.')
param accessPolicyName string = 'default'

@description('Specifies the principal (object) id the access policy is assigned to. For a managed identity, this is its principal id, never its client id.')
param principalId string

//********************************************
// Resources
//********************************************
resource cluster 'Microsoft.Cache/redisEnterprise@2026-09-01' existing = {
  name: clusterName
}

resource database 'Microsoft.Cache/redisEnterprise/databases@2026-09-01' existing = {
  parent: cluster
  name: 'default'
}

// An Azure Managed Redis database authorizes a Microsoft Entra principal with an access policy assignment of the
// database, not with an Azure RBAC role assignment. The name of an assignment takes letters and digits only: it is the
// object id without its dashes, so a second deployment updates the same assignment instead of creating a duplicate.
resource accessPolicyAssignment 'Microsoft.Cache/redisEnterprise/databases/accessPolicyAssignments@2026-09-01' = {
  parent: database
  name: replace(principalId, '-', '')
  properties: {
    accessPolicyName: accessPolicyName
    user: {
      objectId: principalId
    }
  }
}

//********************************************
// Outputs
//********************************************
output id string = accessPolicyAssignment.id
output name string = accessPolicyAssignment.name
