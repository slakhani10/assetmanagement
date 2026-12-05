resource "azurerm_service_plan" "main" {
  name                = "asp-${local.name}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  os_type             = "Linux"
  sku_name            = var.app_service_sku
  tags                = local.tags
}

resource "azurerm_linux_web_app" "main" {
  name                = local.web_app_name
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name
  service_plan_id     = azurerm_service_plan.main.id
  https_only          = true
  tags                = local.tags

  # Private only: no public inbound; reachable through the private endpoint below.
  public_network_access_enabled = false
  # Outbound: all traffic goes into the VNet (Postgres, Blob, Key Vault private endpoints; NAT for internet).
  virtual_network_subnet_id = azurerm_subnet.app_integration.id

  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }
  key_vault_reference_identity_id = azurerm_user_assigned_identity.app.id

  site_config {
    always_on                         = true
    vnet_route_all_enabled            = true
    ftps_state                        = "Disabled"
    minimum_tls_version               = "1.2"
    scm_minimum_tls_version           = "1.2"
    http2_enabled                     = true
    health_check_path                 = "/healthz"
    health_check_eviction_time_in_min = 5
    # Apply database migrations (serialised across instances), then start the web server.
    app_command_line = "python migrate.py && python -m gunicorn --preload --bind=0.0.0.0:8000 --workers 3 --timeout 120 --access-logfile - --error-logfile - wsgi:app"

    application_stack {
      python_version = var.python_version
    }
  }

  app_settings = merge({
    # Code: a pre-built zip in private Blob Storage, fetched with the managed identity. The URL is set by
    # scripts/deploy_app.sh on every deployment (see lifecycle below); until the first one, the site has
    # no code to run.
    WEBSITE_RUN_FROM_PACKAGE                     = "${azurerm_storage_account.main.primary_blob_endpoint}${azurerm_storage_container.deployments.name}/not-deployed-yet.zip"
    WEBSITE_RUN_FROM_PACKAGE_BLOB_MI_RESOURCE_ID = azurerm_user_assigned_identity.app.id
    SCM_DO_BUILD_DURING_DEPLOYMENT               = "false"
    ENABLE_ORYX_BUILD                            = "false"
    PYTHONPATH                                   = "/home/site/wwwroot/packages"
    WEBSITES_PORT                                = "8000"

    # Secrets are Key Vault references resolved by the platform over the private endpoint.
    DATABASE_URL = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.database_url.versionless_id})"
    SECRET_KEY   = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.flask_secret.versionless_id})"

    AZURE_CLIENT_ID           = azurerm_user_assigned_identity.app.client_id
    AZURE_STORAGE_ACCOUNT_URL = azurerm_storage_account.main.primary_blob_endpoint
    AZURE_STORAGE_CONTAINER   = azurerm_storage_container.documents.name
    MAX_UPLOAD_MB             = "50"
    }, local.entra_enabled ? {
    # Sign-in uses the managed identity as a federated credential instead of a client secret.
    OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID = azurerm_user_assigned_identity.app.client_id
  } : {})

  # Microsoft Entra ID sign-in in front of every page (App Service Authentication / "Easy Auth").
  dynamic "auth_settings_v2" {
    for_each = local.entra_enabled ? [1] : []
    content {
      auth_enabled           = true
      require_authentication = true
      require_https          = true
      unauthenticated_action = "RedirectToLoginPage"
      default_provider       = "azureactivedirectory"
      excluded_paths         = ["/healthz"] # platform health probe

      active_directory_v2 {
        client_id                  = var.entra_app_client_id
        tenant_auth_endpoint       = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
        client_secret_setting_name = "OVERRIDE_USE_MI_FIC_ASSERTION_CLIENTID"
        allowed_audiences          = ["api://${var.entra_app_client_id}", var.entra_app_client_id]
      }

      login {
        token_store_enabled = true
        logout_endpoint     = "/.auth/logout"
      }
    }
  }

  logs {
    detailed_error_messages = true
    failed_request_tracing  = false
    http_logs {
      file_system {
        retention_in_days = 7
        retention_in_mb   = 35
      }
    }
  }

  depends_on = [
    azurerm_role_assignment.app_blob,
    azurerm_role_assignment.app_kv,
    azurerm_private_endpoint.blob,
    azurerm_private_endpoint.vault,
    azurerm_subnet_nat_gateway_association.app_integration,
    azurerm_postgresql_flexible_server_database.app,
    azuread_application_federated_identity_credential.web_app,
  ]

  lifecycle {
    # Application deployments change this; Terraform must not roll the site back to an older package.
    ignore_changes = [app_settings["WEBSITE_RUN_FROM_PACKAGE"]]

    precondition {
      condition     = !var.enable_entra_auth || (var.entra_app_client_id != null && var.entra_app_client_id != "")
      error_message = "enable_entra_auth needs entra_app_client_id (output of infra/bootstrap)."
    }
  }
}

resource "azurerm_private_endpoint" "webapp" {
  name                          = "pe-${local.name}-web"
  location                      = data.azurerm_resource_group.main.location
  resource_group_name           = data.azurerm_resource_group.main.name
  subnet_id                     = azurerm_subnet.private_endpoints.id
  custom_network_interface_name = "nic-pe-${local.name}-web"
  tags                          = local.tags

  private_service_connection {
    name                           = "sites"
    private_connection_resource_id = azurerm_linux_web_app.main.id
    subresource_names              = ["sites"]
    is_manual_connection           = false
  }

  # Registers both <app>.privatelink.azurewebsites.net and the scm (Kudu) record.
  private_dns_zone_group {
    name                 = "webapp"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["webapp"].id]
  }
}

resource "azurerm_monitor_diagnostic_setting" "webapp" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_linux_web_app.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log { category = "AppServiceHTTPLogs" }
  enabled_log { category = "AppServiceConsoleLogs" }
  enabled_log { category = "AppServiceAppLogs" }
  enabled_log { category = "AppServicePlatformLogs" }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "postgres" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_postgresql_flexible_server.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log { category = "PostgreSQLLogs" }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "keyvault" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_key_vault.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log { category = "AuditEvent" }

  enabled_metric {
    category = "AllMetrics"
  }
}
