import json
import os
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

import yaml


K8S_VERSION = "1.34.0"
K8S_CRD_SCHEMA = (
    f"https://raw.githubusercontent.com/kubernetes/kubernetes/v{K8S_VERSION}"
    "/api/openapi-spec/v3/apis__apiextensions.k8s.io__v1_openapi.json"
)
ARGO_CRDS = "https://raw.githubusercontent.com/argoproj/argo-cd/v3.2.0/manifests/crds"
ISTIO_REPO = "https://blob.istio.io/istio-release/charts"
MONITORING_REPO = "https://prometheus-community.github.io/helm-charts"
CHART_CACHE = Path(os.environ.get(
    "HELM_REPOSITORY_CACHE",
    Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "helm/repository",
))


class ManifestLoader(yaml.SafeLoader):
    pass



ManifestLoader.add_constructor("tag:yaml.org,2002:value", ManifestLoader.construct_scalar)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs).stdout


def documents(path):
    return [doc for doc in yaml.load_all(path.read_text(), Loader=ManifestLoader) if doc]


def strict_schema(schema):
    if schema.get("x-kubernetes-int-or-string"):
        schema.setdefault("anyOf", [{"type": "integer"}, {"type": "string"}])
    if "properties" in schema and not schema.get("x-kubernetes-preserve-unknown-fields"):
        schema.setdefault("additionalProperties", False)
    for child in schema.get("properties", {}).values():
        strict_schema(child)
    for key in ("items", "additionalProperties", "not"):
        child = schema.get(key)
        if isinstance(child, dict):
            strict_schema(child)
    for key in ("allOf", "anyOf", "oneOf"):
        for child in schema.get(key, []):
            strict_schema(child)


def write_crd_schemas(manifests, directory, kubernetes_openapi):
    components = json.loads(kubernetes_openapi.read_text())["components"]
    for schema in components["schemas"].values():
        strict_schema(schema)
    crd_schema = {
        "$ref": "#/components/schemas/"
                "io.k8s.apiextensions-apiserver.pkg.apis.apiextensions.v1.CustomResourceDefinition",
        "components": components,
    }
    crd_filename = "apiextensions.k8s.io_customresourcedefinition_v1.json"
    (directory / crd_filename).write_text(json.dumps(crd_schema))
    for path in manifests:
        for crd in documents(path):
            if crd["kind"] != "CustomResourceDefinition":
                continue
            spec = crd["spec"]
            kind = spec["names"]["kind"].lower()
            for version in spec["versions"]:
                if version["served"]:
                    schema = version["schema"]["openAPIV3Schema"]
                    schema["properties"].update({
                        "apiVersion": {"const": f"{spec['group']}/{version['name']}"},
                        "kind": {"const": spec["names"]["kind"]},
                        "metadata": {"$ref": f"{crd_filename}#/components/schemas/"
                                             "io.k8s.apimachinery.pkg.apis.meta.v1.ObjectMeta"},
                    })
                    strict_schema(schema)
                    name = f"{spec['group']}_{kind}_{version['name']}.json"
                    (directory / name).write_text(json.dumps(schema))


def chart_path(work, chart, version, repository):
    archive = f"{chart}-{version}.tgz"
    for directory in (CHART_CACHE, work):
        if (directory / archive).is_file():
            return directory / archive
    run("helm", "pull", chart, "--repo", repository, "--version", version,
        "--destination", work)
    return work / archive


def render(work, env, release, chart, namespace, values):
    args = ("-f", values, "--namespace", namespace, "--kube-version", K8S_VERSION)
    print(f"Helm: {env}/{release}", flush=True)
    run("helm", "lint", chart, *args)
    output = work / f"{env}-{release}.yaml"
    with output.open("w") as stream:
        run("helm", "template", release, chart, *args, "--include-crds", stdout=stream)
    return output


def main(work):
    platform = work / "platform"
    shutil.copytree("infra/platform", platform, ignore=shutil.ignore_patterns(
        ".terraform", "terraform.tfstate*",
    ))
    terraform = ("terraform", f"-chdir={platform}")
    run(*terraform, "init", "-backend=false", "-input=false")
    run(*terraform, "validate")
    (platform / "render_override.tf").write_text('terraform {\n  backend "local" {}\n}\n')
    run(*terraform, "init", "-input=false")
    argocd_crds = [work / f"{kind}-crd.yaml" for kind in ("application", "appproject")]
    for path in argocd_crds:
        run("curl", "-fsSL", "--retry", "2", "--max-time", "60",
            f"{ARGO_CRDS}/{path.name}", "-o", path)
    kubernetes_openapi = work / "kubernetes-crd-openapi.json"
    run("curl", "-fsSL", "--retry", "2", "--max-time", "60",
        K8S_CRD_SCHEMA, "-o", kubernetes_openapi)

    cache = work / "schema-cache"
    cache.mkdir()
    platform_values = (
        "jsonencode({version=local.istio_version, base=local.istio_base_values, "
        "istiod=local.istiod_values, gateway=local.istio_gateway_values, "
        "monitoring=var.monitoring_values_file})\n"
    )
    rendered = {}
    for env, address in (("dev", "192.0.2.10"), ("prod", "192.0.2.20")):
        output = run(*terraform, "console", f"-var-file=envs/{env}.tfvars",
                     f"-var=gateway_public_ip={address}", stdout=subprocess.PIPE,
                     input=platform_values)
        settings = json.loads(json.loads(output))
        rendered[env] = [render(work, env, "foodorder", "deploy", "foodorder",
                                f"deploy/values-{env}.yaml")]
        for name, release, namespace in (
            ("base", "istio-base", "istio-system"),
            ("istiod", "istiod", "istio-system"),
            ("gateway", "istio-ingressgateway", "istio-ingress"),
        ):
            values = work / f"{env}-{name}-values.json"
            values.write_text(json.dumps(settings[name]))
            chart = chart_path(work, name, settings["version"], ISTIO_REPO)
            rendered[env].append(render(work, env, release, chart, namespace, values))
        chart = chart_path(work, "kube-prometheus-stack", "96.2.1", MONITORING_REPO)
        rendered[env].append(render(work, env, "monitoring", chart, "monitoring",
                                    platform / settings["monitoring"]))

    for env, manifests in rendered.items():
        schemas = work / f"{env}-schemas"
        schemas.mkdir()
        write_crd_schemas([*argocd_crds, *manifests], schemas, kubernetes_openapi)
        expected = {f"monitoring.coreos.com_{kind}_v1.json" for kind in (
            "prometheus", "servicemonitor", "podmonitor", "prometheusrule",
        )}
        if not expected <= {path.name for path in schemas.iterdir()}:
            raise SystemExit(f"{env}: в выводе Helm отсутствуют CRD мониторинга")
        monitoring = documents(manifests[-1])
        if not any(doc["kind"] == "Prometheus" for doc in monitoring) or not any(
            doc["kind"] == "Deployment"
            and doc["metadata"].get("labels", {}).get("app") == "kube-prometheus-stack-operator"
            for doc in monitoring
        ):
            raise SystemExit(f"{env}: в выводе Helm отсутствуют Prometheus или Operator")
        common_manifests = ("deploy/argocd", "monitoring") if env == "dev" else ()
        run("kubeconform", "-strict", "-summary", "-kubernetes-version", K8S_VERSION,
            "-cache", cache, "-schema-location",
            str(schemas / "{{.Group}}_{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"),
            "-schema-location", "default", *manifests, *common_manifests)

    rule_files = []
    for path in sorted(Path("monitoring").rglob("*.yaml")):
        for index, doc in enumerate(documents(path)):
            if doc["kind"] == "PrometheusRule":
                rule_file = work / f"{path.stem}-{index}-rules.yaml"
                rule_file.write_text(yaml.safe_dump(doc["spec"], allow_unicode=True))
                rule_files.append(rule_file)
    if not rule_files:
        raise SystemExit("Правила PrometheusRule не найдены")
    run("promtool", "check", "rules", *rule_files)


if __name__ == "__main__":
    os.chdir(Path(__file__).resolve().parents[1])
    with TemporaryDirectory(prefix="foodorder-dz4-") as temp:
        main(Path(temp))
