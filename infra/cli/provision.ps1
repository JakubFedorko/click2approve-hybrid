param(
    [Parameter(Mandatory = $true)]
    [string]$EnvironmentName,

    [Parameter(Mandatory = $false)]
    [string]$Location = "westeurope"
)

$rg = "rg-click2approve-$EnvironmentName"
$suffix = Get-Random -Minimum 1000 -Maximum 9999
$sb = "sb-c2a-$EnvironmentName-$suffix"
$st = ("stc2a{0}{1}" -f $EnvironmentName, $suffix).ToLower().Replace("-", "")
$func = "func-c2a-$EnvironmentName-$suffix"
$kv = "kv-c2a-$EnvironmentName-$suffix"

Write-Host "Creating resource group: $rg"
az group create --name $rg --location $Location

Write-Host "Creating Service Bus namespace: $sb"
az servicebus namespace create --name $sb --resource-group $rg --location $Location --sku Standard
az servicebus queue create --resource-group $rg --namespace-name $sb --name approval-notifications --max-delivery-count 5 --lock-duration PT30S --enable-dead-lettering-on-message-expiration true
az servicebus queue create --resource-group $rg --namespace-name $sb --name workflow-events --max-delivery-count 5 --lock-duration PT30S --enable-dead-lettering-on-message-expiration true

Write-Host "Creating storage account: $st"
az storage account create --name $st --resource-group $rg --location $Location --sku Standard_LRS --kind StorageV2
az storage container create --name user-files --account-name $st --auth-mode login

Write-Host "Creating Function App: $func"
az functionapp create --name $func --resource-group $rg --consumption-plan-location $Location --runtime dotnet-isolated --runtime-version 8 --functions-version 4 --storage-account $st
az functionapp identity assign --name $func --resource-group $rg

Write-Host "Creating Key Vault: $kv"
az keyvault create --name $kv --resource-group $rg --location $Location

Write-Host "Provisioning complete."
Write-Host "Resource Group: $rg"
Write-Host "Service Bus: $sb"
Write-Host "Storage: $st"
Write-Host "Function App: $func"
Write-Host "Key Vault: $kv"
