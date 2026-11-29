import { avisoUrlBase, setConfigApi, useConfigApi } from './apiConfig'

export function ConfigPanel() {
  const { token, urlBase, preferCode } = useConfigApi()
  const aviso = avisoUrlBase(urlBase)
  const preferLimpio = preferCode.trim()
  const preferCodeInvalido = preferLimpio !== '' && !/^\d{3}$/.test(preferLimpio)

  return (
    <div className="config-inline">
      <label className="token-campo" htmlFor="token">
        <span>Token JWT</span>
        <input
          id="token"
          type="password"
          autoComplete="off"
          placeholder="Token en memoria"
          value={token}
          onChange={(e) => setConfigApi({ token: e.target.value })}
        />
      </label>
      <span className={`badge ${token.trim() ? 'badge-ok' : 'badge-info'}`}>
        {token.trim() ? 'Cargado' : 'Sin token'}
      </span>
      <details className="ajustes-api">
        <summary>Ajustes API</summary>
        <div className="ajustes-popover">
          <div className="campo">
            <label htmlFor="url-base">URL base</label>
            <input
              id="url-base"
              type="text"
              autoComplete="off"
              placeholder="Vacío = proxy de Vite"
              value={urlBase}
              onChange={(e) => setConfigApi({ urlBase: e.target.value })}
              aria-invalid={aviso !== null}
            />
            {aviso !== null && <p className="aviso" role="alert">{aviso}</p>}
            <p className="nota">Vacío usa el proxy. Acepta http:// o https://.</p>
          </div>
          <div className="campo">
            <label htmlFor="prefer-code">Prefer: code=...</label>
            <input
              id="prefer-code"
              type="text"
              inputMode="numeric"
              autoComplete="off"
              placeholder="Vacío = respuesta normal"
              value={preferCode}
              aria-invalid={preferCodeInvalido}
              onChange={(e) => setConfigApi({ preferCode: e.target.value })}
            />
            {preferCodeInvalido && (
              <p className="aviso" role="alert">
                Ingresá un código HTTP de 3 dígitos o dejalo vacío.
              </p>
            )}
            <p className="nota">Solo para desarrollo con Prism.</p>
          </div>
        </div>
      </details>
    </div>
  )
}
