# Emulator capability spike: localstack (2026-12-19)

| Capability | Result | Note |
|---|---|---|
| organizations: create-organization | ERROR |  |
| s3: create bucket + object lock config | OK |  |
| s3control: account public access block | ERROR |  aws: [ERROR]: Could not connect to the endpoint URL: "http://000000000000.127.0.0.1:4566/v20180820/configurat |
| s3: server access logging | OK |  |
| cloudtrail: org trail with validation | UNSUPPORTED |  aws: [ERROR]: An error occurred (InternalFailure) when calling the CreateTrail operation: Sorry, the cloudtra |
| cloudtrail: data event selectors | UNSUPPORTED |  aws: [ERROR]: An error occurred (InternalFailure) when calling the PutEventSelectors operation: Sorry, the cl |
| config: configuration recorder | OK |  |
| config: delivery channel | OK |  |
| guardduty: create detector | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the CreateDetector operation: Sorry, the guard |
| guardduty: org admin account | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the EnableOrganizationAdminAccount operation:  |
| securityhub: enable | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the EnableSecurityHub operation: Sorry, the se |
| securityhub: org admin account | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the EnableOrganizationAdminAccount operation:  |
| accessanalyzer: org analyzer | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the CreateAnalyzer operation: Sorry, the acces |
| sso-admin: list instances | UNSUPPORTED |  aws: [ERROR]: An error occurred (InternalFailure) when calling the ListInstances operation: Sorry, the sso-ad |
| iam: central root access management | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the EnableOrganizationsRootCredentialsManageme |
| iam: account password policy | OK |  |
| events: put rule | OK |  |
| sns: create topic | OK |  |
| budgets: create budget | ERROR |  aws: [ERROR]: An error occurred (InternalFailure) when calling the CreateBudget operation: Sorry, the budgets |
| ce: anomaly monitor | UNSUPPORTED |  aws: [ERROR]: An error occurred (InternalFailure) when calling the CreateAnomalyMonitor operation: Sorry, the |
| ec2: vpc + subnet | OK |  |
| ec2: nat gateway | OK |  |
| ec2: flow logs to s3 | OK |  |
| ec2: vpc gateway endpoint (s3) | OK |  |
| ec2: ebs default encryption | OK |  |
| kms: create key | OK |  |
| logs: create log group | OK |  |
