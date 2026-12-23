import L from 'leaflet'
import { IGN } from './map-config'

function initializeMap(id) {
    const map = L.map(id, { renderer: L.canvas() }).setView([46.505, 2], 5)
    L.tileLayer(IGN.url, IGN.config).addTo(map)

    const markersfg = L.featureGroup().addTo(map)
    const linesfg = L.featureGroup().addTo(map)
    return { map, markersfg, linesfg }
}

function TransitLinesStyle(feature) {
    if (feature.geometry.type !== 'Point') {
        return { color: feature.properties.route_color, weight: 5 }
    } else {
        return {}
    }
}

function createStopsMarkers(_geoJsonPoint, latlng) {
    return L.circleMarker(latlng, { fillColor: 'white', color: 'black', fillOpacity: 1, weight: 3, radius: 5 })
}

function setZoomEvents(map, fg) {
    map.on('zoomend', () => {
        if (map.getZoom() >= 14) {
            fg.setStyle({ fillColor: 'white', color: 'black', fillOpacity: 1, weight: 3, radius: 5 })
        } else {
            fg.setStyle({ fillColor: 'white', color: 'black', fillOpacity: 1, weight: 1, radius: 2 })
        }
    })
}

function GeojsonMap(fillMapFunction, mapDivId, infoDivId, geojsonUrl, filesize, maxSize, msg1, msg2) {
    const sizeMB = filesize / 1024 / 1024
    const infoDiv = document.getElementById(infoDivId)
    const mapDiv = document.getElementById(mapDivId)

    if (sizeMB > maxSize / 1024 / 1024) {
        // for large files, user has to click to download and see the file
        infoDiv.innerHTML = `<div>${msg1} (${Math.round(sizeMB)} Mo).</div>
            <button class="button">
            ${msg2}
            </button>`
        infoDiv.addEventListener('click', function () {
            // show anyway
            GeojsonMap(fillMapFunction, mapDivId, infoDivId, geojsonUrl, 0, maxSize, msg1, msg2)
        })
        mapDiv.outerHTML = `<div id="${mapDivId}"></div>`
    } else {
        infoDiv.outerHTML = ''
        mapDiv.outerHTML = `<div id="${mapDivId}" class="geojson-map"></div>`
        fillMapFunction(mapDivId, geojsonUrl)
    }
}

function TransitMap(mapDivId, geojsonUrl) {
    const { map, markersfg, linesfg } = initializeMap(mapDivId)
    fetch(geojsonUrl)
        .then(data => data.json())
        .then(geojson => {
            const stops = L.geoJSON(geojson, {
                pointToLayer: createStopsMarkers,
                style: TransitLinesStyle,
                filter: feature => feature.geometry.type === 'Point'
            }).addTo(markersfg)

            stops.bindPopup(layer => {
                return formatPopupContent(layer.feature.properties)
            })

            const lines = L.geoJSON(geojson, {
                style: TransitLinesStyle,
                filter: feature => feature.geometry.type !== 'Point',
                onEachFeature: (_feature, layer) => {
                    layer.on('mouseover', () => {
                        layer.bringToFront()
                        stops.bringToFront()
                        lines.setStyle({ weight: 3 })
                        layer.setStyle({ weight: 10 })
                    })
                    layer.on('mouseout', () => {
                        lines.resetStyle()
                    })
                }
            }).addTo(linesfg)

            lines.bindPopup(layer => {
                return formatPopupContent(layer.feature.properties)
            })

            lines.bringToBack()
            stops.bringToFront()

            setZoomEvents(map, stops)

            const bounds = markersfg.getBounds()
            if (bounds.isValid()) {
                map.fitBounds(markersfg.getBounds())
            }
        })
        .catch(_ => console.log('invalid geojson'))
}

function GenericLinesStyle(_feature) {
    return { weight: 3 }
}

function createPointsMarkers(_geoJsonPoint, latlng) {
    return L.circleMarker(latlng, { stroke: false, color: '#0066db', fillOpacity: 0.7 })
}

function formatPopupContent(content) {
    return `<pre>${JSON.stringify(content, null, 2)}</pre>`
}

function GenericMap(mapDivId, geojsonUrl) {
    const { map, markersfg, linesfg } = initializeMap(mapDivId)
    fetch(geojsonUrl)
        .then(data => data.json())
        .then(geojson => {
            const markers = L.geoJSON(geojson, {
                pointToLayer: createPointsMarkers,
                filter: feature => feature.geometry.type === 'Point'
            }).addTo(markersfg)

            markers.bindPopup(layer => formatPopupContent(layer.feature.properties))

            const lines = L.geoJSON(geojson, {
                style: GenericLinesStyle,
                filter: feature => feature.geometry.type !== 'Point'
            }).addTo(linesfg)

            lines.bindPopup(layer => {
                return formatPopupContent(layer.feature.properties)
            })

            lines.bringToBack()
            markers.bringToFront()

            if (linesfg.getBounds().isValid()) {
                map.fitBounds(linesfg.getBounds())
            } else if (markersfg.getBounds().isValid()) {
                map.fitBounds(markersfg.getBounds())
            }
        })
        .catch(_ => console.log('invalid geojson'))
}

function TransitGeojsonMap(mapDivId, infoDivId, geojsonUrl, filesize = 0, maxSize = 0, msg1 = '', msg2 = '') {
    GeojsonMap(TransitMap, mapDivId, infoDivId, geojsonUrl, filesize, maxSize, msg1, msg2)
}

function GenericGeojsonMap(mapDivId, infoDivId, geojsonUrl, filesize = 0, maxSize = 0, msg1 = '', msg2 = '') {
    GeojsonMap(GenericMap, mapDivId, infoDivId, geojsonUrl, filesize, maxSize, msg1, msg2)
}

window.TransitGeojsonMap = TransitGeojsonMap
window.GenericGeojsonMap = GenericGeojsonMap
