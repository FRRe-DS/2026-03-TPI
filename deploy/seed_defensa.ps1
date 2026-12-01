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
    'grupo-02' = @('servicio', 'conductores-be', 'ubicacion-be', 'SERVICIO')
    'grupo-04' = @('servicio', 'conductor-be', 'ubicacion-be', 'solicitud-be', 'SERVICIO')
    'grupo-13' = @('servicio', 'solicitud-be', 'SERVICIO')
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

    if ($clientEntry.Key -ceq 'grupo-02') {
        $audienceMapperName = 'm3-account-audience'
        $audienceMapperBody = @{
            name = $audienceMapperName
            protocol = 'openid-connect'
            protocolMapper = 'oidc-audience-mapper'
            consentRequired = $false
            config = @{
                'included.client.audience' = 'account'
                'id.token.claim' = 'false'
                'access.token.claim' = 'true'
            }
        }
        $clientMappers = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models" -Headers $headers
        $audienceMapper = $clientMappers | Where-Object name -eq $audienceMapperName | Select-Object -First 1
        if ($audienceMapper -and (
            $audienceMapper.protocolMapper -ne $audienceMapperBody.protocolMapper -or
            $audienceMapper.config.'included.client.audience' -ne $audienceMapperBody.config.'included.client.audience' -or
            $audienceMapper.config.'access.token.claim' -ne $audienceMapperBody.config.'access.token.claim'
        )) {
            Invoke-RestMethod -Method Delete -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models/$($audienceMapper.id)" -Headers $headers | Out-Null
            $audienceMapper = $null
        }
        if (-not $audienceMapper) {
            Invoke-RestMethod -Method Post -Uri "$adminUrl/clients/$($targetClient.id)/protocol-mappers/models" `
                -Headers $headers -ContentType 'application/json' -Body ($audienceMapperBody | ConvertTo-Json -Depth 8 -Compress) | Out-Null
        }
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
$group04Client = $clients | Where-Object { $_.clientId -ceq 'grupo-04' } | Select-Object -First 1
if (-not $group04Client) { throw "Keycloak client 'grupo-04' was not found." }
$group04Secret = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($group04Client.id)/client-secret" -Headers $headers
if ([string]::IsNullOrWhiteSpace($group04Secret.value)) { throw 'Keycloak did not return a secret for grupo-04.' }
$env:G15_CLIENT_SECRET = $group04Secret.value
$group02Client = $clients | Where-Object { $_.clientId -ceq 'grupo-02' } | Select-Object -First 1
if (-not $group02Client) { throw "Keycloak client 'grupo-02' was not found." }
$group02Secret = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients/$($group02Client.id)/client-secret" -Headers $headers
if ([string]::IsNullOrWhiteSpace($group02Secret.value)) { throw 'Keycloak did not return a secret for grupo-02.' }
$env:G2_CLIENT_SECRET = $group02Secret.value

Invoke-Compose up -d --remove-orphans --wait --wait-timeout 120 api m3-g02 frontend m5-g13
Invoke-Compose exec -T m5-g13 python crear_tablas.py

$seedSql = @"
INSERT INTO drivers (id, identity_subject, display_name, qualification_status, first_name, last_name, version)
VALUES
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'Ana Lopez', 'APPROVED', 'Ana', 'Lopez', 1),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'Bruno Diaz', 'APPROVED', 'Bruno', 'Diaz', 1),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003', 'Carla Gomez', 'PENDING', 'Carla', 'Gomez', 1),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'Diego Ruiz', 'APPROVED', 'Diego', 'Ruiz', 1)
ON CONFLICT (id) DO UPDATE SET
    identity_subject = EXCLUDED.identity_subject,
    display_name = EXCLUDED.display_name,
    qualification_status = EXCLUDED.qualification_status,
    first_name = EXCLUDED.first_name,
    last_name = EXCLUDED.last_name,
    version = EXCLUDED.version,
    updated_at = NOW();

INSERT INTO vehicles (id, driver_id, vehicle_type, plate, make, model, model_year, qualification_status, driver_version)
VALUES
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'AUTO', 'G02A001', 'Test', 'Auto', 2024, 'APPROVED', 1),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'MOTO', 'G02M002', 'Test', 'Moto', 2024, 'APPROVED', 1),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003', 'AUTO', 'G02A003', 'Test', 'Auto', 2024, 'PENDING', 1),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'AUTO', 'G02A004', 'Test', 'Auto', 2024, 'APPROVED', 1)
ON CONFLICT (id) DO UPDATE SET
    driver_id = EXCLUDED.driver_id,
    vehicle_type = EXCLUDED.vehicle_type,
    plate = EXCLUDED.plate,
    make = EXCLUDED.make,
    model = EXCLUDED.model,
    model_year = EXCLUDED.model_year,
    qualification_status = EXCLUDED.qualification_status,
    driver_version = EXCLUDED.driver_version;

INSERT INTO vehicle_services (vehicle_id, service_type)
VALUES
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'AUTO'),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'MOTO'),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003', 'AUTO'),
    ('b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'AUTO')
ON CONFLICT (vehicle_id, service_type) DO NOTHING;

INSERT INTO availability_intents (
    id, driver_id, vehicle_id, connected, available, status, desired_version, applied_version, occupied
)
VALUES
    ('c1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', 'b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', TRUE, TRUE, 'APPLIED', 1, 1, FALSE),
    ('c1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', 'b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', TRUE, TRUE, 'APPLIED', 1, 1, FALSE),
    ('c1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', 'b1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', TRUE, TRUE, 'APPLIED', 1, 1, FALSE)
ON CONFLICT (driver_id) DO UPDATE SET
    vehicle_id = EXCLUDED.vehicle_id,
    connected = EXCLUDED.connected,
    available = EXCLUDED.available,
    status = EXCLUDED.status,
    desired_version = EXCLUDED.desired_version,
    applied_version = EXCLUDED.applied_version,
    occupied = EXCLUDED.occupied,
    updated_at = NOW();

INSERT INTO driver_locations (driver_id, latitude, longitude, recorded_at)
VALUES
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001', -27.4511, -58.9867, NOW()),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002', -27.4525, -58.9855, NOW()),
    ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004', -27.4518, -58.9872, NOW())
ON CONFLICT (driver_id) DO UPDATE SET
    latitude = EXCLUDED.latitude,
    longitude = EXCLUDED.longitude,
    recorded_at = EXCLUDED.recorded_at;

DELETE FROM availability_intents WHERE driver_id = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003';
DELETE FROM driver_locations WHERE driver_id = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003';
"@
Invoke-Compose exec -T m3g02db psql -U m3_user -d m3_db --set=ON_ERROR_STOP=1 -c $seedSql

$eligibleSql = "SELECT COUNT(*) FROM availability_intents a JOIN drivers d ON d.id=a.driver_id JOIN vehicles v ON v.id=a.vehicle_id WHERE d.id IN ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004') AND a.connected AND a.available AND d.qualification_status='APPROVED' AND v.qualification_status='APPROVED' AND ((d.id IN ('a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001','a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004') AND v.vehicle_type='AUTO') OR (d.id='a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002' AND v.vehicle_type='MOTO'))"
$eligibleCount = (& docker compose -f $composeFile exec -T m3g02db psql -U m3_user -d m3_db -At --set=ON_ERROR_STOP=1 -c $eligibleSql).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Could not verify eligible M3 drivers.' }
if ([int]$eligibleCount -ne 3) { throw "Expected 2 approved, available AUTO drivers and 1 approved MOTO driver in M3; found $eligibleCount." }
$carlaPendingSql = "SELECT COUNT(*) FROM drivers WHERE id='a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003' AND qualification_status='PENDING' AND NOT EXISTS (SELECT 1 FROM availability_intents WHERE driver_id='a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003')"
$carlaPendingCount = (& docker compose -f $composeFile exec -T m3g02db psql -U m3_user -d m3_db -At --set=ON_ERROR_STOP=1 -c $carlaPendingSql).Trim()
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

$m3IntegrationProbe = @'
import json
import httpx
from app.servicios.candidatosCercanos import M3_BASE_URL, _construir_headers_m3

response = httpx.get(
    f"{M3_BASE_URL}/conductores",
    headers=_construir_headers_m3(),
    timeout=15,
)
try:
    payload = response.json()
except ValueError:
    payload = response.text
print(f"GET {M3_BASE_URL}/conductores status_code={response.status_code} json={json.dumps(payload, ensure_ascii=False)}")
response.raise_for_status()
if not isinstance(payload, list):
    raise RuntimeError(f"M3 returned {type(payload).__name__}; expected a JSON list.")
'@
$encodedM3IntegrationProbe = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($m3IntegrationProbe))
$pythonM3IntegrationCommand = "import base64; exec(base64.b64decode('$encodedM3IntegrationProbe'))"
Invoke-Compose exec -T api python -c $pythonM3IntegrationCommand

$integrationProbe = @'
import os
import json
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
m4_json = m4_response.json()
print(f"GET {os.environ['M4_URL']}/api/v1/conductores/cercanos status_code={m4_response.status_code} json={json.dumps(m4_json, ensure_ascii=False)}")
m4_response.raise_for_status()
m4_ids = [driver.get("conductor_id") for driver in m4_json.get("conductores", [])]
expected_auto_ids = [
    "a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001",
    "a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004",
]
if m4_ids != expected_auto_ids:
    raise RuntimeError(f"M4 returned AUTO driver IDs {m4_ids}; expected exactly {expected_auto_ids}.")

print(f"M5 service token verified; M4={m4_response.status_code} ({len(m4_json['conductores'])} drivers).")
'@
$encodedIntegrationProbe = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($integrationProbe))
$pythonIntegrationCommand = "import base64; exec(base64.b64decode('$encodedIntegrationProbe'))"
Invoke-Compose exec -T m5-g13 python -c $pythonIntegrationCommand

$tokenRequest = @'
import base64
import json
import os
import urllib.parse
import urllib.request

token_url = "http://keycloak-server:8080/realms/ds-2026-realm/protocol/openid-connect/token"
form = urllib.parse.urlencode({
    "grant_type": "client_credentials",
    "client_id": "grupo-04",
    "client_secret": os.environ["G15_CLIENT_SECRET"],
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
Remove-Item Env:\G2_CLIENT_SECRET -ErrorAction SilentlyContinue
Remove-Item Env:\G15_CLIENT_SECRET -ErrorAction SilentlyContinue

Write-Output 'Defense seed completed; M5 database created, M5-G13 keycloak service token verified, and grupo-04 JWT copied to the Windows clipboard.'
