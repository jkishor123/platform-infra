# Emulator capability spike: moto (2026-12-19)

| Capability | Result | Note |
|---|---|---|
| organizations: create-organization | OK |  |
| organizations: enable SCP policy type | OK |  |
| organizations: create SCP | OK |  |
| organizations: attach SCP | OK |  |
| organizations: enable service access (guardduty) | OK |  |
| organizations: register delegated admin | OK |  |
| s3: create bucket + object lock config | OK |  |
| s3control: account public access block | ERROR |  aws: [ERROR]: Could not connect to the endpoint URL: "http://000000000000.127.0.0.1:5555/v20180820/configurat |
| s3: server access logging | ERROR |  aws: [ERROR]: An error occurred (InvalidTargetBucketForLogging) when calling the PutBucketLogging operation:  |
| cloudtrail: org trail with validation | OK |  |
| cloudtrail: data event selectors | OK |  |
| config: configuration recorder | OK |  |
| config: delivery channel | OK |  |
| guardduty: create detector | OK |  |
| guardduty: org admin account | OK |  |
| securityhub: enable | OK |  |
| securityhub: org admin account | ERROR |  aws: [ERROR]: An error occurred (InvalidInputException) when calling the EnableOrganizationAdminAccount opera |
| accessanalyzer: org analyzer | ERROR |  aws: [ERROR]: An error occurred (500) when calling the CreateAnalyzer operation (reached max retries: 2): <!d |
| sso-admin: list instances | OK |  |
| iam: central root access management | ERROR |  aws: [ERROR]: Unable to parse response (syntax error: line 1, column 0), invalid XML received. Further retrie |
| iam: account password policy | OK |  |
| events: put rule | OK |  |
| sns: create topic | OK |  |
| budgets: create budget | OK |  |
| ce: anomaly monitor | ERROR |  aws: [ERROR]: An error occurred (500) when calling the CreateAnomalyMonitor operation (reached max retries: 2 |
| ec2: vpc + subnet | OK |  |
| ec2: nat gateway | OK |  |
| ec2: flow logs to s3 | OK |  |
| ec2: vpc gateway endpoint (s3) | OK |  |
| ec2: ebs default encryption | OK |  |
| kms: create key | OK |  |
| logs: create log group | OK |  |
