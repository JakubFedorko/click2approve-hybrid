// Stop mechanisms for the cloud test. Deployed first, before anything that costs money.
//
//  1. Deadline: a Logic App deletes this whole resource group at deadlineUtc (and again every 30 min
//     if the first delete did not go through). It runs in Azure, so it works with the laptop off.
//  2. Budget: when Azure records `budgetAmount` (billing currency, EUR) of actual cost in this group,
//     the budget alert calls a second Logic App that deletes the group. Cost data reaches budgets
//     hours late, which is why the amount is far below the 20 EUR the test may spend.
//
// Both Logic Apps get Contributor on this resource group only, which is enough to delete it.
// The run script itself deletes the group when the test ends; these two are the safety net.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@description('UTC time at which the group is deleted, e.g. 2026-12-13T22:15:00Z.')
param deadlineUtc string

@description('Actual cost (billing currency) at which the budget alert deletes the group.')
param budgetAmount int = 6

@description('First day of the current month, e.g. 2026-12-01T00:00:00Z (budgets start on the 1st).')
param budgetStartDate string

var deleteUri = '${environment().resourceManager}subscriptions/${subscription().subscriptionId}/resourcegroups/${resourceGroup().name}?api-version=2021-04-01'
var contributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b24988ac-6180-42a0-ab88-20f7382dd24c')
var workflowSchema = 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'

var deleteActions = {
  DeleteResourceGroup: {
    type: 'Http'
    runAfter: {}
    inputs: {
      method: 'DELETE'
      uri: deleteUri
      authentication: {
        type: 'ManagedServiceIdentity'
        audience: environment().resourceManager
      }
    }
  }
}

resource deadlineApp 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-c2a-deadline'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    state: 'Enabled'
    definition: {
      '$schema': workflowSchema
      contentVersion: '1.0.0.0'
      triggers: {
        AtDeadline: {
          type: 'Recurrence'
          // A start time in the future makes the first run happen exactly then.
          recurrence: {
            frequency: 'Minute'
            interval: 30
            startTime: deadlineUtc
          }
        }
      }
      actions: deleteActions
      outputs: {}
    }
  }
}

resource budgetApp 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-c2a-budget'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    state: 'Enabled'
    definition: {
      '$schema': workflowSchema
      contentVersion: '1.0.0.0'
      triggers: {
        manual: {
          type: 'Request'
          kind: 'Http'
          inputs: {
            schema: {}
          }
        }
      }
      actions: deleteActions
      outputs: {}
    }
  }
}

resource deadlineRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, deadlineApp.id, 'contributor')
  properties: {
    roleDefinitionId: contributorRoleId
    principalId: deadlineApp.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource budgetRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, budgetApp.id, 'contributor')
  properties: {
    roleDefinitionId: contributorRoleId
    principalId: budgetApp.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-c2a-guard'
  location: 'global'
  properties: {
    groupShortName: 'c2aguard'
    enabled: true
    logicAppReceivers: [
      {
        name: 'delete-resource-group'
        resourceId: budgetApp.id
        callbackUrl: listCallbackUrl(resourceId('Microsoft.Logic/workflows/triggers', budgetApp.name, 'manual'), '2019-05-01').value
        useCommonAlertSchema: true
      }
    ]
  }
}

resource budget 'Microsoft.Consumption/budgets@2023-05-01' = {
  name: 'budget-c2a-guard'
  properties: {
    category: 'Cost'
    amount: budgetAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_GreaterThanOrEqualTo_100_Percent: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Actual'
        // At resource-group scope an action group is enough; no address is written into the template.
        contactEmails: []
        contactGroups: [
          actionGroup.id
        ]
        // Also e-mails the subscription owner, without putting an address in the template.
        contactRoles: [
          'Owner'
        ]
      }
    }
  }
  dependsOn: [
    budgetRole
  ]
}

output deadlineLogicApp string = deadlineApp.name
output budgetLogicApp string = budgetApp.name
output deadlineUtc string = deadlineUtc
