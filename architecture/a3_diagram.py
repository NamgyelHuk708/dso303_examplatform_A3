# Regenerates architecture/a3-architecture.png:  pip install diagrams && python3 architecture/a3_diagram.py architecture/a3-architecture
import sys
from diagrams import Diagram, Cluster, Edge
from diagrams.aws.general import Users, GenericOfficeBuilding
from diagrams.aws.network import Route53, CloudFront, APIGateway
from diagrams.aws.security import WAF, ACM, Cognito, KMS, SecretsManager, IAM, Guardduty
from diagrams.aws.compute import Lambda
from diagrams.aws.database import Dynamodb
from diagrams.aws.storage import S3, S3Glacier, Backup
from diagrams.aws.integration import SQS, SNS, EventbridgeScheduler
from diagrams.aws.engagement import SES
from diagrams.aws.management import Cloudwatch, Cloudtrail, Cloudformation
from diagrams.aws.devtools import XRay
from diagrams.onprem.ci import GithubActions

out = sys.argv[1]
R = "#c62828"
ga = {"fontsize": "20", "labelloc": "t", "pad": "0.4", "nodesep": "0.55", "ranksep": "0.9", "splines": "spline"}
with Diagram("Online exam platform - Assignment 3 revised, cost-optimised design (ap-southeast-1, no VPC)",
             filename=out, outformat="png", show=False, direction="TB", graph_attr=ga):
    students = Users("Students (8,000)\nBhutan")
    staff = Users("Tutors + admins (400)")
    idp = GenericOfficeBuilding("University IdP\n(SAML/OIDC)\n[SPOF-1 accepted]")

    with Cluster("Edge (global) - Delhi edge for Bhutan (T2)"):
        r53 = Route53("Route 53\nalias + health check")
        cf = CloudFront("CloudFront\nPriceClass_200\n(was 100: Marseille)")
        waf = WAF("WAF\nmanaged rules +\nper-IP rate rule")
        acm = ACM("ACM cert")

    with Cluster("Region ap-southeast-1 - every service regional, multi-AZ (AWS-managed AZs)"):
        with Cluster("Identity"):
            cog = Cognito("Cognito Essentials\nfederated SSO\n(top cost $125/mo)")
        with Cluster("API + compute (no VPC, no NAT)"):
            api = APIGateway("HTTP API\nJWT authorizer")
            fn = Lambda("Exam API Lambda\nArm 256 MB, 15 ms\nreserved 200 [SPOF-3 removed]\nPC 50 in exam windows\nexam-paper cache [SPOF-4 removed]")
            sched = EventbridgeScheduler("Scheduler\nopen/close/release")
        with Cluster("Data"):
            ddb = Dynamodb("DynamoDB on-demand\n3-AZ writes, PITR\n[SPOF-5 mitigated: F1]")
            fe = S3("S3 frontend\n(OAC only)")
            sub = S3("S3 submissions\npresigned POST <= 50 MB")
            arc = S3Glacier("Std -> IA 30 d ->\nDeep Archive 180 d ->\ndelete 1,825 d")
        with Cluster("Async"):
            q = SQS("Upload + marking\nqueues, DLQ\n[SPOF-7 mitigated: F3]")
            wk = Lambda("Notifier / marker\nmax concurrency 2")
            sns = SNS("SNS tutor email")
            ses = SES("SES student email")
        with Cluster("Security"):
            sec = [KMS("KMS (3 CMKs,\nBucket Keys)"), SecretsManager("Secrets Manager"), IAM("IAM least privilege"), Guardduty("GuardDuty +\nS3 malware scan")]
        with Cluster("Operate + recover"):
            cw = Cloudwatch("CloudWatch: IA logs,\nalarms throttles/5xx/DLQ\n[SPOF-2 drift caught: F2]")
            xr = XRay("X-Ray 5%")
            ct = Cloudtrail("CloudTrail")
            bk = Backup("AWS Backup\n5 yr + copy to\n2nd region [SPOF-8]")

    with Cluster("Delivery"):
        gh = GithubActions("GitHub Actions (OIDC)\ncanary + auto-rollback\n[SPOF-6 mitigated: F4]")
        cfn = Cloudformation("SAM / CloudFormation")

    students >> Edge(label="1 HTTPS") >> r53 >> cf
    staff >> cf
    cf - waf
    cf - acm
    cf >> Edge(label="static") >> fe
    cf >> Edge(label="/api/*", color="#1565c0", penwidth="2") >> api
    students >> Edge(style="dashed", label="sign-in") >> cog >> Edge(style="dashed") >> idp
    api >> Edge(style="dashed", label="JWT") >> cog
    api >> Edge(color="#1565c0", penwidth="2", label="autosave / load / submit") >> fn >> Edge(color="#1565c0", penwidth="2") >> ddb
    students >> Edge(color="#2e7d32", penwidth="2", label="2 direct upload (presigned POST)") >> sub
    sub >> Edge(color="#2e7d32", label="ObjectCreated") >> q >> Edge(color="#2e7d32") >> wk
    wk >> Edge(color="#2e7d32") >> sns
    wk >> ses
    wk >> ddb
    sub >> arc
    sched >> fn
    ddb >> Edge(style="dotted") >> bk
    fn >> Edge(style="dotted") >> cw
    gh >> cfn
