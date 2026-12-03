{{- define "collector-service.cloudSqlProxy" -}}
- name: cloud-sql-proxy
  image: gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.14.1
  restartPolicy: Always
  args:
    - "--structured-logs"
    - "--port=5432"
    - "--run-connection-test"
    - "--health-check"
    - "--http-address=0.0.0.0"
    - "--http-port=9090"
    - {{ required "cloudSql.connectionName is required" .Values.cloudSql.connectionName | quote }}
  startupProbe:
    httpGet:
      path: /startup
      port: 9090
    periodSeconds: 1
    failureThreshold: 60
  securityContext:
    runAsNonRoot: true
  resources:
    requests:
      cpu: 50m
      memory: 64Mi
{{- end }}

{{- define "collector-service.migrationCopy" -}}
- name: copy-prisma-schema
  image: {{ include "collector-service.image" . | quote }}
  imagePullPolicy: {{ .Values.image.pullPolicy }}
  command: ["sh", "-c", "cp -r /app/prisma /work/"]
  volumeMounts:
    - name: prisma-schema
      mountPath: /work
{{- end }}

{{- define "collector-service.migrationRun" -}}
- name: prisma-migrate
  image: node:22-alpine
  imagePullPolicy: IfNotPresent
  command:
    - sh
    - -c
    - >-
      apk add --no-cache openssl >/dev/null &&
      cd /tmp &&
      npm install --silent prisma@5.22.0 &&
      ./node_modules/.bin/prisma migrate deploy
      --schema /work/prisma/schema.prisma
  env:
    - name: DATABASE_URL
      valueFrom:
        secretKeyRef:
          name: catalog-api-secrets
          key: DATABASE_URL
  volumeMounts:
    - name: prisma-schema
      mountPath: /work
{{- end }}
{{- define "collector-service.image" -}}
{{- if .Values.image.digest -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" .Values.image.digest) -}}
{{- fail "image.digest must be a SHA-256 digest" -}}
{{- end -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- end -}}
{{- end }}
