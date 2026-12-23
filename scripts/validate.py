import json
import re
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
K8S_VERSION = "1.34.0"
ENVIRONMENTS = ("dev", "prod")


def run(*args, cwd=ROOT, capture=False, input_text=None):
    print("+", subprocess.list2cmdline(args), flush=True)
    return subprocess.run(
        args, cwd=cwd, check=True, text=True,
        input=input_text, stdout=subprocess.PIPE if capture else None,
    ).stdout


def check_applications():
    for env in ENVIRONMENTS:
        values = f"deploy/values-{env}.yaml"
        run("helm", "lint", "deploy", "-f", values, "--kube-version", K8S_VERSION)
        manifests = run(
            "helm", "template", "foodorder", "deploy", "-f", values,
            "--namespace", "foodorder", "--kube-version", K8S_VERSION,
            capture=True,
        )
        run(
            "kubeconform", "-strict", "-summary", "-kubernetes-version",
            K8S_VERSION, input_text=manifests,
        )


def check_terraform(work):
    for name in ("terraform", "platform"):
        directory = work / name
        shutil.copytree(
            ROOT / "infra" / name, directory,
            ignore=shutil.ignore_patterns(".terraform", "*.tfstate*", "__pycache__"),
        )
        run("terraform", "init", "-backend=false", "-input=false", cwd=directory)
        run("terraform", "validate", cwd=directory)

    for path in (ROOT / "infra/terraform/backup").glob("*.py"):
        compile(path.read_text(encoding="utf-8"), str(path), "exec")
        print(f"Syntax OK: {path.name}")


def check_monitoring(manifests):
    documents = re.split(r"^---\s*$", manifests, flags=re.MULTILINE)
    required = [
        ("CustomResourceDefinition", f"{name}.monitoring.coreos.com")
        for name in ("prometheuses", "servicemonitors", "podmonitors", "prometheusrules")
    ] + [
        ("Deployment", "monitoring-kube-prometheus-operator"),
        ("Prometheus", None),
    ]
    for kind, name in required:
        if not any(
            re.search(rf"^kind: {kind}$", doc, re.MULTILINE)
            and (name is None or re.search(rf"^  name: {re.escape(name)}$", doc, re.MULTILINE))
            for doc in documents
        ):
            raise RuntimeError(f"Missing monitoring resource: {kind} {name or ''}")


def check_platform(directory):
    (directory / "backend_override.tf").write_text('terraform {\n  backend "local" {}\n}\n')
    run("terraform", "init", "-input=false", cwd=directory)
    expression = (
        "jsonencode({version=local.istio_version,repo=local.istio_repository,"
        "base=local.istio_base_values,istiod=local.istiod_values,"
        "gateway=local.istio_gateway_values})\n"
    )
    for env, ip in zip(ENVIRONMENTS, ("192.0.2.10", "192.0.2.20")):
        output = run(
            "terraform", "console", f"-var-file=envs/{env}.tfvars",
            f"-var=gateway_public_ip={ip}", cwd=directory,
            capture=True, input_text=expression,
        )
        values = json.loads(json.loads(output))
        for chart, release, namespace in (
            ("base", "istio-base", "istio-system"),
            ("istiod", "istiod", "istio-system"),
            ("gateway", "istio-ingressgateway", "istio-ingress"),
        ):
            path = directory / f"{chart}.json"
            path.write_text(json.dumps(values[chart]))
            run(
                "helm", "template", release, chart, "--repo", values["repo"],
                "--version", values["version"], "--namespace", namespace,
                "--kube-version", K8S_VERSION, "-f", str(path), capture=True,
            )

        manifests = run(
            "helm", "template", "monitoring", "kube-prometheus-stack",
            "--repo", "https://prometheus-community.github.io/helm-charts",
            "--version", "96.2.1", "--namespace", "monitoring", "--include-crds",
            "--kube-version", K8S_VERSION,
            "-f", f"infra/platform/monitoring-values-{env}.yaml", capture=True,
        )
        check_monitoring(manifests)


def main():
    check_applications()
    with TemporaryDirectory(prefix="foodorder-dz3-") as work:
        work = Path(work)
        check_terraform(work)
        check_platform(work / "platform")
    print("All local checks passed.")


if __name__ == "__main__":
    main()
