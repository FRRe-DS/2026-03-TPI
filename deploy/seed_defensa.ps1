$ErrorActionPreference = 'Stop'

$composeFile = Join-Path $PSScriptRoot 'compose.defensa.yml'
$adminUrl = 'http://localhost:8080/admin/realms/ds-2026-realm'

function Invoke-Compose {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]] $Arguments)

    & docker compose -f $composeFile @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "docker compose failed: $($Arguments -join ' ')"
    }
}

Invoke-Compose up -d --remove-orphans --wait --wait-timeout 120 keycloak-server

$adminUser = (& docker compose -f $composeFile exec -T keycloak-server printenv KEYCLOAK_ADMIN).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not read KEYCLOAK_ADMIN from Keycloak container.' }
$adminPassword = (& docker compose -f $composeFile exec -T keycloak-server printenv KEYCLOAK_ADMIN_PASSWORD).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not read KEYCLOAK_ADMIN_PASSWORD from Keycloak container.' }

$adminToken = Invoke-RestMethod -Method Post `
    -Uri 'http://localhost:8080/realms/master/protocol/openid-connect/token' `
    -ContentType 'application/x-www-form-urlencoded' `
    -Body @{ grant_type = 'password'; client_id = 'admin-cli'; username = $adminUser; password = $adminPassword }
$headers = @{ Authorization = "Bearer $($adminToken.access_token)" }

$clients = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients" -Headers $headers
$clientRoles = [ordered]@{
    'grupo-04' = @('servicio', 'conductor-be', 'ubicacion-be', 'solicitud-be')
    'grupo-13' = @('servicio', 'solicitud-be')
}

foreach ($clientEntry in $clientRoles.GetEnumerator()) {
    $targetClient = $clients | Where-Object { $_.clientId -ceq $clientEntry.Key } | Select-Object -First 1
    if (-not $targetClient) { throw "Keycloak client '$($clientEntry.Key)' was not found." }
    $serviceAccount = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($targetClient.id)/service-account-user" -Headers $headers

    foreach ($roleName in $clientEntry.Value) {
        $realmRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/roles" -Headers $headers
        $role = $realmRoles | Where-Object { $_.name -ceq $roleName } | Select-Object -First 1
        if (-not $role) {
            Invoke-RestMethod -Method Post -Uri "$adminUrl/roles" -Headers $headers `
                -ContentType 'application/json' -Body (@{ name = $roleName; description = 'Defense service role' } | ConvertTo-Json -Compress) | Out-Null
            $realmRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/roles" -Headers $headers
            $role = $realmRoles | Where-Object { $_.name -ceq $roleName } | Select-Object -First 1
            if (-not $role) { throw "Keycloak role '$roleName' was not created." }
        }

        $assignedRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" -Headers $headers
        if (-not ($assignedRoles | Where-Object { $_.name -ceq $roleName })) {
            $roleBody = ConvertTo-Json -InputObject @(@{ id = $role.id; name = $role.name }) -Compress
            Invoke-RestMethod -Method Post -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" `
                -Headers $headers -ContentType 'application/json' -Body $roleBody | Out-Null
        }
    }

    $mapperName = 'm4-m3-service-role'
    $mapperBody = @{
        name = $mapperName
        protocol = 'openid-connect'
        protocolMapper = 'oidc-usermodel-realm-role-mapper'
        consentRequired = $false
        config = @{
            'claim.name' = 'realm_access.roles'
            'jsonType.label' = 'String'
            multivalued = 'true'
            'id.token.claim' = 'false'
            'access.token.claim' = 'true'
            'userinfo.token.claim' = 'false'
            'introspection.token.claim' = 'true'
        }
    }
    $clientMappers = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models" -Headers $headers
    $mapper = $clientMappers | Where-Object name -eq $mapperName | Select-Object -First 1
    $mapperNeedsReplacement = $mapper -and (
        $mapper.protocolMapper -ne $mapperBody.protocolMapper -or
        $mapper.config.'claim.name' -ne $mapperBody.config.'claim.name' -or
        $mapper.config.'access.token.claim' -ne $mapperBody.config.'access.token.claim'
    )
    if ($mapperNeedsReplacement) {
        Invoke-RestMethod -Method Delete -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models/$($mapper.id)" -Headers $headers | Out-Null
        $mapper = $null
    }
    if (-not $mapper) {
        Invoke-RestMethod -Method Post -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models" `
            -Headers $headers -ContentType 'application/json' -Body ($mapperBody | ConvertTo-Json -Depth 8 -Compress) | Out-Null
    }

    $defaultScopes = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($targetClient.id)/default-client-scopes" -Headers $headers
    $m2Scope = $defaultScopes | Where-Object name -eq 'm2-token' | Select-Object -First 1
    if ($m2Scope) {
        Invoke-RestMethod -Method Delete -Uri "$adminUrl/clients/$($targetClient.id)/default-client-scopes/$($m2Scope.id)" -Headers $headers | Out-Null
    }

    if ($clientEntry.Key -ceq 'grupo-13') {
        $realmRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/roles" -Headers $headers
        $assignedRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" -Headers $headers
        foreach ($restrictedRoleName in @('conductores-be', 'ubicacion-be')) {
            $restrictedRole = $realmRoles | Where-Object { $_.name -ceq $restrictedRoleName } | Select-Object -First 1
            $assignedRestrictedRole = $assignedRoles | Where-Object { $_.name -ceq $restrictedRoleName } | Select-Object -First 1
            if ($restrictedRole -and $assignedRestrictedRole) {
                $roleBody = ConvertTo-Json -InputObject @(@{ id = $restrictedRole.id; name = $restrictedRole.name }) -Compress
                Invoke-RestMethod -Method Delete -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" `
                    -Headers $headers -ContentType 'application/json' -Body $roleBody | Out-Null
            }
        }
    }
}

$group13Client = $clients | Where-Object { $_.clientId -ceq 'grupo-13' } | Select-Object -First 1
$group13Secret = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($group13Client.id)/client-secret" -Headers $headers
if ([string]::IsNullOrWhiteSpace($group13Secret.value)) { throw 'Keycloak did not return a secret for grupo-13.' }
$env:M5_G13_CLIENT_SECRET = $group13Secret.value

Invoke-Compose up -d --remove-orphans --wait --wait-timeout 120 api m3-g15 frontend m5-g13
Invoke-Compose exec -T m5-g13 python crear_tablas.py

$updateSql = @"
UPDATE conductor AS c
SET estado = 'DISPONIBLE',
    latitud = seed.latitud,
    longitud = seed.longitud,
    fecha_act_ubic = NOW(),
    fecha_ultimo_cambio_estado = NOW(),
    fecha_actualizacion = NOW()
FROM (VALUES
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001'::uuid, -27.4511::double precision, -58.9867::double precision, 'AUTO'),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002'::uuid, -27.4525::double precision, -58.9855::double precision, 'MOTO'),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004'::uuid, -27.4518::double precision, -58.9872::double precision, 'AUTO')
) AS seed(id_conductor, latitud, longitud, tipo_vehiculo)
JOIN vehiculo AS v
  ON v.id_conductor = seed.id_conductor
 AND v.tipo = seed.tipo_vehiculo
 AND v.estado_habilitacion = 'APROBADA'
WHERE c.id_conductor = seed.id_conductor
  AND v.id_vehiculo = c.id_vehiculo_activo
  AND c.estado_habilitacion = 'APROBADA';
"@
Invoke-Compose exec -T m3g15db psql -U m3user -d m3db --set=ON_ERROR_STOP=1 -c $updateSql

$eligibleSql = "SELECT COUNT(*) FROM conductor c JOIN vehiculo v ON v.id_vehiculo=c.id_vehiculo_activo WHERE c.id_conductor IN ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004') AND c.estado='DISPONIBLE' AND c.estado_habilitacion='APROBADA' AND v.estado_habilitacion='APROBADA' AND ((c.id_conductor IN ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004') AND v.tipo='AUTO') OR (c.id_conductor='a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002' AND v.tipo='MOTO'))"
$eligibleCount = (& docker compose -f $composeFile exec -T m3g15db psql -U m3user -d m3db -At --set=ON_ERROR_STOP=1 -c $eligibleSql).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not verify eligible M3 drivers.' }
if ([int]$eligibleCount -ne 3) { throw "Expected 2 approved, available AUTO drivers and 1 approved MOTO driver in M3; found $eligibleCount." }
$carlaPendingSql = "SELECT COUNT(*) FROM conductor WHERE id_conductor='a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003' AND estado_habilitacion='PENDIENTE'"
$carlaPendingCount = (& docker compose -f $composeFile exec -T m3g15db psql -U m3user -d m3db -At --set=ON_ERROR_STOP=1 -c $carlaPendingSql).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not verify that Carla remains pending in M3.' }
if ([int]$carlaPendingCount -ne 1) { throw "Expected Carla to remain PENDIENTE in M3; found $carlaPendingCount matching rows." }

Invoke-Compose up -d --force-recreate --wait --wait-timeout 120 api frontend m5-g13

$redisSeed = @'
from datetime import datetime, timezone
from uuid import UUID
from app.esquemas.esquemas import Coordenada
from app.modelos.cache_models import CacheEstOp, UbicacionesCond

now = datetime.now(timezone.utc)
drivers = [
    ("a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001", -27.4511, -58.9867),
    ("a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002", -27.4525, -58.9855),
    ("a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004", -27.4518, -58.9872),
]
for driver_id, latitude, longitude in drivers:
    uid = UUID(driver_id)
    location = UbicacionesCond(
        pk=str(uid),
        conductor_id=uid,
        geo=Coordenada(latitud=latitude, longitud=longitude),
        timestamp_ubicacion=now,
    )
    location.save()
    location.expire(604800)
    CacheEstOp(
        pk=str(uid),
        conductor_id=uid,
        connected=True,
        available=True,
        timestamp_evento=now,
    ).save()
print("M4 Redis synchronized: 3 eligible drivers; location TTL = 7 days.")
'@
$encodedSeed = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($redisSeed))
$pythonCode = "import base64; exec(base64.b64decode('$encodedSeed'))"
Invoke-Compose exec -T api python -c $pythonCode

$integrationProbe = @'
import os
import httpx
import jwt
from app.auth import obtener_token_servicio

token = obtener_token_servicio()
claims = jwt.decode(token, options={"verify_signature": False})
roles = set(claims.get("realm_access", {}).get("roles", []))
required_roles = {"servicio", "solicitud-be"}
if claims.get("iss") != os.environ["KEYCLOAK_ISSUER"] or not required_roles.issubset(roles):
    raise RuntimeError("M5 service token has an unexpected issuer or is missing integration roles.")
if "ubicacion-be" in roles or "conductores-be" in roles:
    raise RuntimeError("The grupo-13 service token has roles that must not authorize driver location writes.")

headers = {"Authorization": f"Bearer {token}"}
m4_response = httpx.get(
    f"{os.environ['M4_URL']}/api/v1/conductores/cercanos",
    params={
        "origen_latitud": -27.4511,
        "origen_longitud": -58.9867,
        "tipo_vehiculo": "AUTO",
        "limite": 10,
    },
    headers=headers,
    timeout=15,
)
m4_response.raise_for_status()
if len(m4_response.json().get("conductores", [])) < 2:
    raise RuntimeError("M4 returned fewer than two seeded drivers to M5.")

m3_response = httpx.get(
    f"{os.environ['M3_URL']}/api/v1/conductores",
    params={"estado": "DISPONIBLE", "habilitado": "true", "tipo_vehiculo": "AUTO"},
    headers=headers,
    timeout=15,
)
m3_response.raise_for_status()
if len(m3_response.json()) < 2:
    raise RuntimeError("M3 returned fewer than two eligible drivers to M5.")

print(f"M5 service token verified; M4={m4_response.status_code} ({len(m4_response.json()['conductores'])} drivers), M3={m3_response.status_code} ({len(m3_response.json())} drivers).")
'@
$encodedIntegrationProbe = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($integrationProbe))
$pythonIntegrationCommand = "import base64; exec(base64.b64decode('$encodedIntegrationProbe'))"
Invoke-Compose exec -T m5-g13 python -c $pythonIntegrationCommand

$tokenRequest = @'
import base64
import json
import urllib.parse
import urllib.request

token_url = "http://keycloak-server:8080/realms/ds-2026-realm/protocol/openid-connect/token"
form = urllib.parse.urlencode({
    "grant_type": "client_credentials",
    "client_id": "grupo-04",
    "client_secret": "c91a5d72-3e84-4b16-8f20-a6d9c713e542",
}).encode()
request = urllib.request.Request(token_url, data=form, headers={"Content-Type": "application/x-www-form-urlencoded"})
with urllib.request.urlopen(request, timeout=15) as response:
    token = json.load(response)["access_token"]
payload_part = token.split(".")[1]
payload_part += "=" * (-len(payload_part) % 4)
claims = json.loads(base64.urlsafe_b64decode(payload_part))
expected_issuer = "http://keycloak-server:8080/realms/ds-2026-realm"
if claims.get("iss") != expected_issuer or claims.get("azp") != "grupo-04":
    raise RuntimeError("Keycloak returned a token with an unexpected issuer or client.")
roles = claims.get("realm_access", {}).get("roles", [])
required = {"servicio", "conductor-be", "ubicacion-be", "solicitud-be"}
if not required.issubset(set(roles)):
    raise RuntimeError("Token is missing one or more required realm roles.")
print(token)
'@
$encodedTokenRequest = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($tokenRequest))
$pythonTokenCommand = "import base64; exec(base64.b64decode('$encodedTokenRequest'))"
$accessToken = (& docker compose -f $composeFile exec -T api python -c $pythonTokenCommand).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not obtain and validate the grupo-04 access token inside api.' }
if ([string]::IsNullOrWhiteSpace($accessToken)) { throw 'Keycloak returned an empty access token.' }
Set-Clipboard -Value $accessToken
Remove-Item Env:\M5_G13_CLIENT_SECRET -ErrorAction SilentlyContinue

Write-Output 'Defense seed completed; M5 database created, M5-G13 keycloak service token verified, and grupo-04 JWT copied to the Windows clipboard.'
