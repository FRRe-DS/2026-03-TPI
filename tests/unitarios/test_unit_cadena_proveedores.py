from types import SimpleNamespace
from unittest.mock import Mock, mock_open, patch

import pytest
from geopy.exc import GeocoderTimedOut, GeopyError

from app.esquemas.esquemas import ConsultaGeocodificacion
from app.errores.exceptionsSemanticos import DependenciaNoDisponible, TiempoAgotado
from app.servicios.cadenaDeProveedores import AdaptadorEncadenado, BalanceadorExternoGeocodif
from app.servicios.geocodif_diccionario import Dicc_geocodif
from app.servicios.geocodif_Geopy import ProovedorGeoRef_Geopy

CONSULTA = ConsultaGeocodificacion(direccion='Plaza', localidad='Resistencia', pais='ar')
COINCIDENCIA = dict(latitud=-27.4, longitud=-59, etiqueta='Plaza', confianza=1)
TRACE_ID = 'unit-test'


@pytest.fixture
def cadena():
    return AdaptadorEncadenado(proveedor_local=Mock(), proveedor_ext=Mock())


def test_prioridad_local(cadena):
    esperado = {'coincidencias': [COINCIDENCIA]}
    cadena.proveedorLocal.buscar.return_value = esperado
    assert cadena.resolver(CONSULTA, trace_id=TRACE_ID) is esperado
    cadena.proveedorLocal.buscar.assert_called_once_with(CONSULTA, TRACE_ID)
    cadena.proveedorExt.buscar.assert_not_called()


@pytest.mark.parametrize('local', [{}, {'coincidencias': []}])
@pytest.mark.parametrize('externo', [{'coincidencias': []}, {'coincidencias': [COINCIDENCIA]}])
def test_fallback_y_ambos_vacios(cadena, local, externo):
    cadena.proveedorLocal.buscar.return_value = local
    cadena.proveedorExt.buscar.return_value = externo
    assert cadena.resolver(CONSULTA, trace_id=TRACE_ID) is externo
    cadena.proveedorExt.buscar.assert_called_once_with(CONSULTA, TRACE_ID)


@pytest.mark.parametrize('error', [DependenciaNoDisponible(), TiempoAgotado()])
def test_error_externo_devuelve_fallback_local(cadena, error):
    fallback_local = {'coincidencias': []}
    cadena.proveedorLocal.buscar.return_value = fallback_local
    cadena.proveedorExt.buscar.side_effect = error

    assert cadena.resolver(CONSULTA, trace_id=TRACE_ID) is fallback_local


def test_fallback_si_local_falla(cadena):
    cadena.proveedorLocal.buscar.side_effect = OSError('archivo ilegible')
    cadena.proveedorExt.buscar.return_value = {'coincidencias': [COINCIDENCIA]}
    assert cadena.resolver(CONSULTA, trace_id=TRACE_ID) == {'coincidencias': [COINCIDENCIA]}
    cadena.proveedorExt.buscar.assert_called_once_with(CONSULTA, TRACE_ID)


def test_balanceador_pasa_trace_id_al_proveedor():
    proveedor = Mock()
    balanceador = BalanceadorExternoGeocodif([proveedor])

    balanceador.buscar(CONSULTA, TRACE_ID)

    proveedor.buscar.assert_called_once_with(CONSULTA, TRACE_ID)


def test_balanceador_intenta_el_siguiente_proveedor_si_el_primero_falla():
    proveedor_offline = Mock()
    proveedor_offline.buscar.side_effect = DependenciaNoDisponible()
    proveedor_disponible = Mock()
    resultado = {'coincidencias': [COINCIDENCIA]}
    proveedor_disponible.buscar.return_value = resultado
    balanceador = BalanceadorExternoGeocodif(
        [proveedor_offline, proveedor_disponible]
    )

    assert balanceador.buscar(CONSULTA, TRACE_ID) is resultado
    proveedor_offline.buscar.assert_called_once_with(CONSULTA, TRACE_ID)
    proveedor_disponible.buscar.assert_called_once_with(CONSULTA, TRACE_ID)


def test_cadena_real_propaga_trace_y_devuelve_catalogo_en_modo_offline():
    body = ConsultaGeocodificacion(
        direccion='French 414',
        localidad='Resistencia',
        pais='ar',
    )
    geopy_offline = Mock()
    geopy_offline.buscar.side_effect = DependenciaNoDisponible()
    photon_offline = Mock()
    photon_offline.buscar.side_effect = TiempoAgotado()
    catalogo = Dicc_geocodif()
    catalogo.ubicaciones_conocidas = {'nea': []}
    balanceador = BalanceadorExternoGeocodif([geopy_offline, photon_offline])
    cadena = AdaptadorEncadenado(
        proveedor_local=catalogo,
        proveedor_ext=balanceador,
    )

    resultado = cadena.resolver(body, trace_id=TRACE_ID)

    assert resultado == {'coincidencias': []}
    geopy_offline.buscar.assert_called_once_with(body, TRACE_ID)
    photon_offline.buscar.assert_called_once_with(body, TRACE_ID)


@pytest.mark.parametrize('existe,contenido,esperado', [
    (True, '{"nea": []}', {'nea': []}), (False, '', {}), (True, 'json roto', {}),
])
def test_carga_archivo_aislada(existe, contenido, esperado):
    with patch('app.servicios.geocodif_diccionario.Path.exists', return_value=existe), \
         patch('builtins.open', mock_open(read_data=contenido)) as abrir:
        assert Dicc_geocodif('virtual.json').ubicaciones_conocidas == esperado
        if existe:
            abrir.assert_called_once()
        else:
            abrir.assert_not_called()


def test_error_lectura():
    with patch('app.servicios.geocodif_diccionario.Path.exists', return_value=True), \
         patch('builtins.open', side_effect=OSError('sin permiso')):
        assert Dicc_geocodif('virtual.json').ubicaciones_conocidas == {}


@pytest.mark.parametrize('texto,esperado', [('', ''), ('  ÁRBOL Ñandú  ', 'arbol nandu')])
def test_normalizacion(texto, esperado):
    assert Dicc_geocodif._normalizar_texto(texto) == esperado


@pytest.mark.parametrize('direccion,numero', [('Plaza', 1), ('Plaza central de la ciudad', 1), ('Desconocido', 0), ('', 0)])
def test_busqueda_local_y_alias_sin_duplicados(direccion, numero):
    datos = {'nea': [{**COINCIDENCIA, 'alias': ['otro', 'Plaza central', 'Plaza']}]}
    with patch.object(Dicc_geocodif, '_cargar_en_memoria', return_value=datos):
        proveedor = Dicc_geocodif()
    # Namespace permite cubrir defensas internas que Pydantic impide alcanzar.
    resultado = proveedor.buscar(SimpleNamespace(direccion=direccion, localidad='', pais=''), TRACE_ID)
    assert resultado == {'coincidencias': [COINCIDENCIA] * numero}


@pytest.fixture
def geopy():
    with patch('app.servicios.geocodif_Geopy.Nominatim') as constructor, \
         patch('app.servicios.geocodif_Geopy.time.time', return_value=100), \
         patch('app.servicios.geocodif_Geopy.time.sleep') as dormir:
        proveedor = ProovedorGeoRef_Geopy(user_agent='unitarios')
        constructor.assert_called_once_with(user_agent='unitarios')
        yield proveedor, dormir


@pytest.mark.parametrize('importance,esperado', [(None, 1), (-1, 0), (2, 1), (0.4, 0.4)])
def test_mapeo_geopy_y_parametros(geopy, importance, esperado):
    proveedor, dormir = geopy
    proveedor.servicioExt.geocode.return_value = [SimpleNamespace(
        latitude=-27.4, longitude=-59, address='Plaza', raw={'importance': importance})]
    assert proveedor.buscar(CONSULTA, TRACE_ID) == {'coincidencias': [{**COINCIDENCIA, 'confianza': esperado}]}
    proveedor.servicioExt.geocode.assert_called_once_with('plaza, resistencia',
        viewbox=[(-27.2, -59.5), (-28.5, -58.7)], bounded=True,
        country_codes='ar', exactly_one=False, timeout=5)
    dormir.assert_not_called()
    assert proveedor._ultimo_tiempo_consulta == 100


@pytest.mark.parametrize('vacio', [None, []])
def test_geopy_sin_resultados_y_rate_limit(geopy, vacio):
    proveedor, dormir = geopy
    proveedor._ultimo_tiempo_consulta = 99.5
    proveedor.servicioExt.geocode.return_value = vacio
    consulta = SimpleNamespace(direccion='Plaza', localidad='', pais='ar')
    assert proveedor.buscar(consulta, TRACE_ID) == {'coincidencias': []}
    dormir.assert_called_once_with(0.8)
    assert proveedor.servicioExt.geocode.call_args.args == ('Plaza',)


@pytest.mark.parametrize('error,status,clase_esperada', [
    (GeocoderTimedOut, 504, TiempoAgotado),
    (GeopyError, 503, DependenciaNoDisponible),
])
def test_geopy_traduce_error_y_actualiza_reloj(geopy, error, status, clase_esperada):
    proveedor, _ = geopy
    proveedor.servicioExt.geocode.side_effect = error('fallo')
    with pytest.raises(clase_esperada) as exc:
        proveedor.buscar(CONSULTA, TRACE_ID)
    assert exc.value.status == status
    assert proveedor._ultimo_tiempo_consulta == 100
