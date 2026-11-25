# Copilot instructions for this Terraform repository

Use these rules whenever you generate or edit Terraform in this repo (GitHub Copilot in VS Code, Copilot Chat, or the coding agent).

## Module rules
- Prefer Azure Verified Modules (`Azure/avm-res-*`, `Azure/avm-ptn-*`, `Azure/avm-utl-*`) from the Terraform Registry. Use a raw `azurerm_*` resource only when no AVM module exists, and say so in a comment.
- Always pin an exact module `version = "x.y.z"`. Never use ranges, `latest`, or a Git branch.
- Do not invent module inputs. Check the module's Inputs and Outputs on its registry page, or in `.terraform/modules/<name>/variables.tf`, before using an argument. If you are unsure, say so.
- Use the module's standard interfaces: `private_endpoints`, `role_assignments`, `diagnostic_settings`, `managed_identities`, `tags`, `lock`.

## Security defaults
- Private endpoints for PaaS services. Public network access disabled unless a variable explicitly enables it.
- Managed identities and Azure RBAC. No passwords, keys, SAS tokens or connection strings with secrets in code, tfvars or state when an identity-based option exists.
- Entra-only authentication for Azure SQL.
- Never commit `terraform.tfvars`, state files or plan files.

## Structure and style
- One AVM module call per file, named `avm.<thing>.tf`. Shared names go in `locals.tf`.
- Variables need `type` and `description`; add `validation` for constrained values.
- Run `terraform fmt` and `terraform validate` before proposing changes. Explain what a `terraform plan` would change.
- Production changes go through a pull request: CI plans, a reviewer approves, merge applies.
