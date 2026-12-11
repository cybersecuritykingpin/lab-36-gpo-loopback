# Lab 36 — Troubleshoot loopback processing

A lockdown policy for a shared server is linked to the server's OU, and contractors who log on there still get a full desktop. Fixing it means understanding the difference between user and computer policy, and the setting built for exactly this: loopback processing.

You deploy a small Active Directory environment in your own Azure subscription: a domain controller, **DC01**, and a member server, **APP01**. A script breaks something in one of 3 ways. Each break comes with a ticket. You investigate with the same tools admins use at work, fix the cause, and run a verifier that reports `PASS` or `FAIL`.

## What you'll learn

A GPO has two halves:

- **Computer Configuration** applies to computers in the OUs where the GPO is linked.
- **User Configuration** applies to users in the OUs where the GPO is linked, on whatever computer they use.

So a GPO with user settings, linked to a *server's* OU, normally does nothing for the people who log on to that server. **Loopback processing** changes that. It's a computer setting (Computer Configuration › Administrative Templates › System › Group Policy › **Configure user Group Policy loopback processing mode**). It tells a computer to also apply the user settings from GPOs linked to the computer's own OU:

- **Merge**: the user's normal user policy, then the computer's. On conflicts, the computer's wins.
- **Replace**: only the computer's user policy. The user's normal policy is ignored.

Microsoft's examples are shared machines such as Remote Desktop servers, kiosks, and classroom PCs.

Microsoft's references: [Loopback processing of Group Policy](https://learn.microsoft.com/troubleshoot/windows-server/group-policy/loopback-processing-of-group-policy) · [Applying GPOs to Remote Desktop servers](https://learn.microsoft.com/troubleshoot/windows-server/group-policy/apply-group-policy-objects-rds).

## The environment

```text
corp.example.test
└── Corp
    ├── Servers              ← APP01. "Shared Server Lockdown" and "Shared Server Loopback" are linked here.
    └── Users
        └── Contractors      ← c.jones, a member of the Contractors group
```

| GPO | Half used | Purpose |
|---|---|---|
| Shared Server Lockdown | User Configuration | Prohibits Control Panel and the Command Prompt. Security filtering applies it to **Contractors** only, so admins keep a normal desktop on APP01. |
| Shared Server Loopback | Computer Configuration | Turns on loopback processing in Merge mode on computers in Servers |

When everything works, c.jones gets a locked-down desktop on APP01, and only there.

## 1. Deploy the lab

You need:

- An Azure subscription where you can create a resource group, two Windows VMs, networking, and VM Run Commands
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.7 or later and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- A Remote Desktop client
- Your current public IPv4 address (search "what is my IP")

Run these commands locally from the repository root:

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with `/32` on the end, for example `203.0.113.42/32`. Review the plan and approve it.

Terraform creates both VMs, promotes DC01 to a new forest, joins APP01 to the domain, and creates the contractor account and both GPOs. Each VM restarts once on its own. **The whole apply takes about 30–45 minutes.** Azure charges apply while the lab exists.

When it finishes, get your connection details:

```sh
terraform output -raw dc_rdp_address
terraform output -raw app01_rdp_address
terraform output -raw domain_admin_password
```

Run the password command in a private terminal. Terraform state holds the generated passwords, so keep state, plans, and passwords private until teardown is complete.

## 2. Connect

Use Remote Desktop to connect to both servers as `CORP\Administrator` with the domain admin password:

- **DC01** is where you run the lab script and make most changes.
- **APP01** is the server where users hit the problem.

Each `Break` prints the contractor test account, **c.jones**, and a password. Log on to APP01 as c.jones to see the problem: try opening Control Panel and Command Prompt. Investigate as CORP\Administrator. A user's settings apply at logon, so sign c.jones out and back in after each change.

## 3. Work a ticket

On DC01, open **Windows PowerShell as Administrator** and start a scenario:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
```

The script breaks the environment and prints the ticket. Then:

1. Reproduce the symptom.
2. Collect evidence (see the tools below).
3. Find the cause and fix it.
4. Check your fix:

   ```powershell
   C:\Lab\Invoke-Lab.ps1 -Action Verify
   ```

Verify checks where the GPOs are linked, their status and filtering, and whether APP01 has loopback turned on. If c.jones is logged on to APP01, it also checks the live session. A fix that works only by breaking something else fails.

Work through scenarios 1 to 3. Each `Break` starts from a clean, healthy state.

| Scenario | Ticket |
|---|---|
| 1 | Contractors aren't locked down on the shared server |
| 2 | Someone turned on loopback, and it still doesn't work |
| 3 | The lockdown stopped after someone made GPOs "process faster" |

Stuck? The answers and explanations are in [SOLUTIONS.md](SOLUTIONS.md). Try each ticket on your own first.

### Tools to use

On **APP01**, signed in as **c.jones**, in PowerShell:

| Command | What it tells you |
|---|---|
| `gpresult /r /scope user` | Which user GPOs applied for c.jones on this computer, and whether loopback was used |
| `gpresult /h $env:TEMP\gp.html` | Full report for the signed-in user |

On **APP01** as CORP\Administrator: `gpresult /r /scope computer` shows the computer's GPOs. Loopback appears in the computer report's settings.

On **DC01**, in **Group Policy Management** (`gpmc.msc`):

- A GPO's **Details** tab shows **GPO Status**, for example whether its user or computer half is disabled.
- A GPO's **Scope** tab shows where it's linked and its security filtering.
- **Group Policy Modeling** can simulate c.jones on APP01, with or without loopback.

### Start over

If you get lost or break something else, restore the healthy state:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Reset
```

## 4. Tear down

From your local repository, record the resource group name, then destroy everything. Enter the same values you used to deploy.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should print `false`. After teardown, delete local state backups, saved plans, and any copies of the passwords.

## Troubleshooting the lab itself

- **Apply fails at a Run Command step** (`initialize-forest`, `join-domain`, or `initialize-lab`). Read that step's output in the Azure portal: open the VM, then **Operations → Run command**. From the command line: `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab36-dc --name initialize-lab --expand instanceView`. Steps on APP01 use `--vm-name lab36-app01`. Run `terraform apply` again to retry; finished steps are skipped.
- **RDP times out.** Make sure both VMs are running and that your public IP still matches the `/32` you entered. If it changed, run `terraform apply` with the new address.
- **You can't log on to APP01 with a domain account.** Log on as `.\labbootstrap` with `terraform output -raw bootstrap_password`, then check that APP01 can reach DC01.
- **Verify says it can't reach APP01.** Wait for APP01 to finish any restart and try again.
- **Terraform reports a VM size restriction.** Pick a size or region your subscription allows: `-var 'vm_size=YOUR_SIZE'`, `-var 'member_vm_size=YOUR_SIZE'`, or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

## Safety notes

- Inbound RDP is allowed only from the single IP address you enter. Everything else from the internet is denied. No scenario changes the network rules or Remote Desktop.
- Each VM reaches the internet outbound through its own public IP (for Windows Update and activation). Nothing from the internet can start a connection to the VMs except RDP from your IP.
- All names, accounts, passwords, and the `corp.example.test` domain are fictional. Test account passwords the lab prints are for this lab only.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
