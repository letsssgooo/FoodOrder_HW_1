{{- define "foodorder.name" -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "foodorder.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{- define "foodorder.workload" -}}
{{- $name := include "foodorder.name" . -}}
{{- $labels := include "foodorder.selectorLabels" . -}}
{{- $resources := required "Select values-dev.yaml or values-prod.yaml to set resources" (default .Values.global.resources .Values.resources) -}}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  {{- if not .Values.hpa }}
  replicas: {{ default .Values.global.replicaCount .Values.replicaCount }}
  {{- end }}
  selector:
    matchLabels:
      {{- $labels | nindent 6 }}
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0
  template:
    metadata:
      labels:
        {{- $labels | nindent 8 }}
        sidecar.istio.io/inject: "true"
      annotations:
        sidecar.istio.io/nativeSidecar: "true"
        sidecar.istio.io/rewriteAppHTTPProbers: "true"
        sidecar.istio.io/proxyCPU: {{ .Values.global.istio.cpuRequest | quote }}
        sidecar.istio.io/proxyMemory: {{ .Values.global.istio.memoryRequest | quote }}
    spec:
      terminationGracePeriodSeconds: 60
      {{- if .Values.global.topologySpread }}
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: DoNotSchedule
          nodeTaintsPolicy: Honor
          labelSelector:
            matchLabels:
              {{- $labels | nindent 14 }}
      {{- end }}
      containers:
        - name: app
          image: {{ printf "%s/%s:%s" .Values.global.imageRegistry .Chart.Name .Chart.AppVersion | quote }}
          ports:
            - name: http
              containerPort: 8080
            - name: metrics
              containerPort: 9102
            {{- with .Values.grpcPort }}
            - name: grpc
              containerPort: {{ . }}
            {{- end }}
          resources:
            {{- toYaml $resources | nindent 12 }}
          startupProbe:
            httpGet:
              path: /livez
              port: http
            periodSeconds: 2
            failureThreshold: 30
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            periodSeconds: 2
          livenessProbe:
            httpGet:
              path: /livez
              port: http
            periodSeconds: 10
          lifecycle:
            preStop:
              sleep:
                seconds: 5
---
apiVersion: v1
kind: Service
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  selector:
    {{- $labels | nindent 4 }}
  ports:
    - name: http
      port: 80
      targetPort: http
    - name: metrics
      port: 9102
      targetPort: metrics
    {{- with .Values.grpcPort }}
    - name: grpc
      port: {{ . }}
      targetPort: grpc
    {{- end }}
{{- if .Values.global.pdbEnabled }}
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      {{- $labels | nindent 6 }}
{{- end }}
{{- with .Values.hpa }}
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: {{ $name }}
  minReplicas: {{ .minReplicas }}
  maxReplicas: {{ .maxReplicas }}
  metrics:
    - type: ContainerResource
      containerResource:
        name: cpu
        container: app
        target:
          type: Utilization
          averageUtilization: {{ .averageUtilization }}
{{- end }}
{{- end -}}
