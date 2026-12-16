/* eslint no-unused-vars: [2, {"args": "after-used", "varsIgnorePattern": "autoCompletejs"}] */
/* global contactId, labels */
// https://github.com/babel/babel/issues/9849
require('regenerator-runtime')
const AutoComplete = require('@tarekraafat/autocomplete.js/dist/autoComplete')
const { sanitizeHtml } = require('./lib/sanitize-html.js')

new AutoComplete({
    data: {
        src: async () => {
            const query = document.querySelector('#autoComplete').value
            const source = await fetch(`/api/autocomplete?q=${query}`)
            let data = await source.json()
            data = [
                {
                    name: labels['search-description'].replace('$query', query),
                    value: query,
                    type: 'description',
                    position: 1,
                    url: `/datasets?q=${query}`
                },
                ...data.map((el, index) => {
                    return {
                        ...el,
                        value: el.name,
                        position: index + 2
                    }
                })
            ]
            return data
        },
        keys: ['name'],
        cache: false
    },
    selector: '#autoComplete',
    submit: true,
    threshold: 1,
    debounce: 200,
    highlight: true,
    searchEngine: (query, record) => {
        if (!record) return
        // inspired by the 'loose' searchEngine, but that always matches
        query = query
            .replace(/ /g, '')
            .normalize('NFD')
            .replace(/[\u0300-\u036f]/g, '')
        const recordLowerCase = record
            .toLowerCase()
            .normalize('NFD')
            .replace(/[\u0300-\u036f]/g, '')
        const fullMatchPos = recordLowerCase.indexOf(query)
        if (fullMatchPos >= 0) {
            // full query match has priority
            const html = `${record.slice(0, fullMatchPos)}<span class="autoComplete_highlighted">${record.slice(fullMatchPos, fullMatchPos + query.length)}</span>${record.slice(fullMatchPos + query.length)}`
            return sanitizeHtml(html)
        } else {
            const match = []
            let searchPosition = 0
            for (let number = 0; number < recordLowerCase.length; number++) {
                let recordChar = record[number]
                if (searchPosition < query.length && recordLowerCase[number] === query[searchPosition]) {
                    recordChar = `<span class="autoComplete_highlighted">${recordChar}</span>`
                    searchPosition++
                }
                match.push(recordChar)
            }
            return sanitizeHtml(match.join(''))
        }
    },
    resultsList: {
        maxResults: 7,
        id: 'autoComplete_list',
        destination: '#autoCompleteResults',
        position: 'beforeend',
        tag: 'ul'
    },
    resultItem: {
        element: (source, data) => {
            const html = `<div><span class="autocomplete_name">${data.match}</span><span class="autocomplete_type">${labels[data.value.type] || ''}</span></div>`
            source.innerHTML = sanitizeHtml(html)
        },
        tag: 'li',
        highlight: 'autoComplete_highlighted',
        selected: 'autoComplete_selected'
    }
})

document.addEventListener('keydown', function (event) {
    if (event.key === '/' && !['INPUT', 'TEXTAREA'].includes(document.activeElement.tagName)) {
        const searchInput = document.getElementById('autoComplete')
        if (searchInput) {
            event.preventDefault()
            searchInput.focus()
        }
    }
})

document.querySelector('#autoComplete').addEventListener('selection', function (event) {
    // A suggestion was picked: follow it instead of submitting the search form
    event.detail.event.preventDefault()
    const selection = event.detail.selection.value

    // Log the selected value
    fetch('/api/features/autocomplete', {
        method: 'POST',
        headers: {
            'content-type': 'application/json'
        },
        body: JSON.stringify({
            ...selection,
            contact_id: contactId
        })
    })

    // Redirect to the target URL
    window.location = selection.url
})
