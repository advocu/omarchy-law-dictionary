.pragma library

// Offline search for the Law Dictionary bar widget. Pure JavaScript with no QML
// types, so the same file runs in the shell and under node in tests.
//
// The index (data/LawIndex-1.js ... LawIndex-5.js) carries every searchable field already folded
// by tools/build_shards.py. buildIndex only builds row objects; it never folds.
// search(index, query) runs synchronously on each keystroke. Ranks, best first:
//   0 exact term (or exact variant)
//   1 term prefix
//   2 variant prefix
//   3 prefix of a later word in the term or a variant
//   4 meaning text: prefix of a word in the 80-character preview
//   5 fuzzy term (only when the ranks above found few hits)
// Ties sort by folded term, then term. Full meanings are not searched.
// Fuzzy compares only terms that start with the query's first or second letter.

var MAX_RESULTS = 50
var FEW_HITS = 5            // fuzzy runs only below this many prefix hits
var FUZZY_MIN_CHARS = 4
var MAX_FUZZY_RESULTS = 20
var MAX_FUZZY_SCAN = 20000  // cap on terms compared
var FUZZY_MAX_CHARS = 32    // longer queries skip fuzzy

var RANK_EXACT = 0
var RANK_TERM = 1
var RANK_VARIANT = 2
var RANK_TOKEN = 3
var RANK_MEANING = 4
var RANK_FUZZY = 5

var INDEX_FIELDS = ["term", "folded", "variants", "preview", "previewFolded", "shard", "pos", "lang"]
var NO_LANGUAGE = "Language not stated"
var SHARD_NAME = /^defs-([a-z]|other)$/

var MARKS = /[\u0300-\u036f]/g
var HAS_NORMALIZE = typeof "".normalize === "function"
var FALLBACK = {
    "ā": "a", "á": "a", "à": "a", "â": "a", "ä": "a", "ă": "a",
    "ē": "e", "é": "e", "è": "e", "ê": "e", "ë": "e", "ĕ": "e",
    "ī": "i", "í": "i", "ì": "i", "î": "i", "ï": "i", "ĭ": "i",
    "ō": "o", "ó": "o", "ò": "o", "ô": "o", "ö": "o", "ŏ": "o",
    "ū": "u", "ú": "u", "ù": "u", "û": "u", "ü": "u", "ŭ": "u",
    "ȳ": "y", "ý": "y", "ÿ": "y", "ç": "c", "ñ": "n"
}
var NEEDS_FOLD = /[^a-z0-9 ]/
var NEEDS_MARKS = /[æœ\u00c0-\u024f\u0300-\u036f'\u2018\u2019]/

// Same fold as tools/build_shards.py: lower case, NFD without marks, æ to ae,
// œ to oe, apostrophes dropped, other punctuation to a space.
function fold(s) {
    if (s === undefined || s === null) return ""
    var t = String(s).toLowerCase()
    if (NEEDS_MARKS.test(t)) {
        t = t.replace(/æ/g, "ae").replace(/œ/g, "oe")
        if (HAS_NORMALIZE) t = t.normalize("NFD").replace(MARKS, "")
        else t = t.replace(/[^\u0000-\u007f]/g, function(c) { return FALLBACK[c] || c })
        t = t.replace(/['\u2019\u2018]/g, "")
    }
    if (NEEDS_FOLD.test(t)) t = t.replace(/[^a-z0-9]+/g, " ")
    return t.replace(/^ +| +$/g, "")
}

function wordPrefix(hay, q) {
    return hay.indexOf(q) === 0 || hay.indexOf(" " + q) >= 0
}

// ---- Index

function validIndexData(data) {
    if (!data || data.schemaVersion !== 1 || data.kind !== "index") return false
    if (!data.rows || data.rows.length === 0 || !data.shards || data.shards.length === 0) return false
    var f = data.fields
    if (!data.languages || typeof data.languages !== "object") return false
    if (!f || f.length !== INDEX_FIELDS.length) return false
    for (var i = 0; i < f.length; i++) if (f[i] !== INDEX_FIELDS[i]) return false
    return true
}

// One pass, no folding. Row order: INDEX_FIELDS. The item id is the row
// position, so the index and the shards carry no ids.
function buildIndex(data) {
    var rows = data.rows
    var shards = data.shards
    var items = new Array(rows.length)
    var letters = {}
    for (var i = 0; i < rows.length; i++) {
        var r = rows[i]
        items[i] = {
            id: i,
            term: r[0],
            f: r[1],
            v: r[2],
            line: r[3],
            g: r[4],
            shard: shards[r[5]].name,
            pos: r[6],
            lang: r[7],
            langLabel: (r[7] && data.languages[r[7]]) || NO_LANGUAGE
        }
        var L = r[1].charAt(0)
        if (L >= "a" && L <= "z") letters[L] = true
    }
    return { items: items, letters: letters, shards: shards }
}

// ---- Search

function termRank(it, q, oneChar) {
    var v
    if (it.f === q) return RANK_EXACT
    for (v = 0; v < it.v.length; v++)
        if (it.v[v] === q) return RANK_EXACT
    if (it.f.indexOf(q) === 0) return RANK_TERM
    if (oneChar) return -1
    for (v = 0; v < it.v.length; v++)
        if (it.v[v].indexOf(q) === 0) return RANK_VARIANT
    if (it.f.indexOf(" " + q) >= 0) return RANK_TOKEN
    for (v = 0; v < it.v.length; v++)
        if (it.v[v].indexOf(" " + q) >= 0) return RANK_TOKEN
    return -1
}

var FREQ = new Array(128)
var FREQ_GEN = new Array(128)
var freqStamp = 1
for (var _f = 0; _f < 128; _f++) { FREQ[_f] = 0; FREQ_GEN[_f] = 0 }

// Cheap reject before the DP: a prefix of s of length |q|+k must contain all
// but at most k of the query's characters.
function couldMatch(q, s, k) {
    if (s.length < q.length - k) return false
    var n = q.length, m = Math.min(s.length, n + k), i, c
    var stamp = ++freqStamp
    if (stamp > 2000000000) {
        for (i = 0; i < 128; i++) FREQ_GEN[i] = 0
        stamp = freqStamp = 1
    }
    for (i = 0; i < m; i++) {
        c = s.charCodeAt(i)
        if (c >= 128) continue
        if (FREQ_GEN[c] !== stamp) { FREQ_GEN[c] = stamp; FREQ[c] = 0 }
        FREQ[c]++
    }
    var missing = 0
    for (i = 0; i < n; i++) {
        c = q.charCodeAt(i)
        if (c < 128 && FREQ_GEN[c] === stamp && FREQ[c] > 0) FREQ[c]--
        else if (++missing > k) return false
    }
    return true
}

// Edit distance (with adjacent swaps) between q and the closest prefix of s;
// -1 when it is more than k.
function prefixDistance(q, s, k) {
    if (!couldMatch(q, s, k)) return -1
    var n = q.length, m = Math.min(s.length, n + k)
    if (m < n - k) return -1
    var before = null, prev = [], cur = [], j
    for (j = 0; j <= m; j++) prev.push(j)
    for (var i = 1; i <= n; i++) {
        cur = [i]
        var rowMin = i
        var qc = q.charCodeAt(i - 1)
        for (j = 1; j <= m; j++) {
            var d = prev[j - 1] + (qc === s.charCodeAt(j - 1) ? 0 : 1)
            if (prev[j] + 1 < d) d = prev[j] + 1
            if (cur[j - 1] + 1 < d) d = cur[j - 1] + 1
            if (before && j > 1 && qc === s.charCodeAt(j - 2) && q.charCodeAt(i - 2) === s.charCodeAt(j - 1)
                    && before[j - 2] + 1 < d)
                d = before[j - 2] + 1
            cur.push(d)
            if (d < rowMin) rowMin = d
        }
        if (rowMin > k) return -1
        before = prev
        prev = cur
    }
    var min = k + 1
    for (j = Math.max(0, n - k); j <= m; j++) if (prev[j] < min) min = prev[j]
    return min <= k ? min : -1
}

function compareTerms(a, b) {
    if (a.f !== b.f) return a.f < b.f ? -1 : 1
    return a.term < b.term ? -1 : a.term > b.term ? 1 : 0
}

function byRankThenTerm(a, b) {
    if (a.rank !== b.rank) return a.rank - b.rank
    if (a.dist !== b.dist) return a.dist - b.dist
    return compareTerms(a.item, b.item)
}

function toResult(h) {
    return { entry: h.item, rank: h.rank, line: h.item.line }
}

// Returns at most MAX_RESULTS { entry, rank, line } objects. entry is the
// index item (term, shard, pos, ...), not the full meaning.
function search(index, query) {
    var q = fold(query)
    if (!index || q.length === 0) return []
    var items = index.items
    var oneChar = q.length === 1
    var hits = []
    var seen = {}
    var i, it, r
    for (i = 0; i < items.length; i++) {
        it = items[i]
        r = termRank(it, q, oneChar)
        if (r < 0 && !oneChar && wordPrefix(it.g, q)) r = RANK_MEANING
        if (r >= 0) {
            hits.push({ item: it, rank: r, dist: 0 })
            seen[i] = true
        }
    }
    if (q.length >= FUZZY_MIN_CHARS && q.length <= FUZZY_MAX_CHARS && hits.length < FEW_HITS) {
        var k = q.length >= 8 ? 2 : 1
        var fuzzy = []
        var scanned = 0
        // A typo rarely hits the first letter: only terms starting with the
        // query's first letter, or its second (a swap), are compared.
        var c0 = q.charCodeAt(0)
        var c1 = q.charCodeAt(1)
        for (i = 0; i < items.length && scanned < MAX_FUZZY_SCAN; i++) {
            if (seen[i]) continue
            it = items[i]
            var fc = it.f.charCodeAt(0)
            if (fc !== c0 && fc !== c1) continue
            var d = prefixDistance(q, it.f, k)
            scanned++
            if (d >= 0) fuzzy.push({ item: it, rank: RANK_FUZZY, dist: d })
        }
        fuzzy.sort(byRankThenTerm)
        for (i = 0; i < fuzzy.length && i < MAX_FUZZY_RESULTS; i++) hits.push(fuzzy[i])
    }
    hits.sort(byRankThenTerm)
    var out = []
    for (i = 0; i < hits.length && i < MAX_RESULTS; i++) out.push(toResult(hits[i]))
    return out
}

// ---- Browse

function asResults(items) {
    var list = items || []
    var out = []
    for (var i = 0; i < list.length; i++) out.push({ entry: list[i], rank: 0, line: list[i].line })
    return out
}

// Terms whose folded form starts with the letter, in index (A-Z) order.
function entriesWithLetter(index, letter) {
    var L = fold(letter).charAt(0)
    var out = []
    if (!L || !index) return out
    var items = index.items
    for (var i = 0; i < items.length; i++)
        if (items[i].f.charAt(0) === L) out.push(items[i])
    return out
}

// One term for a local calendar day, from the stored order of the index.
function termOfTheDayIndex(items, date) {
    if (!items || items.length === 0) return -1
    var d = date || new Date()
    if (typeof d.getFullYear !== "function") d = new Date(d)
    var dayNumber = Math.floor(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000)
    if (!isFinite(dayNumber)) return -1
    var n = items.length
    return ((dayNumber % n) + n) % n
}

function termOfTheDay(items, date) {
    var i = termOfTheDayIndex(items, date)
    return i < 0 ? null : items[i]
}

// Small deterministic generator seeded by a 32-bit number.
function _seededRng(seed) {
    var s = seed >>> 0
    return function () {
        s = (s + 0x6D2B79F5) >>> 0
        var t = s
        t = Math.imul(t ^ (t >>> 15), t | 1)
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296
    }
}

// A thin entry is a headword with fewer than 3 letters ("A", "C. B") or one
// made only of initials ("B. C.", "F. O. B.").
function _thinTerm(term) {
    var t = String(term || "")
    var words = t.split(/[^A-Za-z]+/).filter(function (w) { return w.length > 0 })
    var letters = 0
    var initials = words.length > 0
    for (var i = 0; i < words.length; i++) {
        letters += words[i].length
        if (words[i].length !== 1) initials = false
    }
    return letters < 3 || initials
}

// count terms for a local calendar day. A generator seeded by the day number
// picks count distinct first letters, in random order, from the letters that
// have usable (not thin) terms, then one usable term for each letter with the
// same generator. The same calendar day and count always give the same list.
function termsOfTheDay(items, date, count) {
    var list = items || []
    var d = date || new Date()
    if (typeof d.getFullYear !== "function") d = new Date(d)
    var dayNumber = Math.floor(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000)
    if (list.length === 0 || !isFinite(dayNumber)) return []
    var c = Math.floor(Number(count))
    if (!isFinite(c) || c < 1) c = 1
    var groups = {}
    var letters = []
    for (var i = 0; i < list.length; i++) {
        var it = list[i]
        if (_thinTerm(it.term)) continue
        var L = String(it.f || it.term || "").charAt(0)
        if (!groups[L]) { groups[L] = []; letters.push(L) }
        groups[L].push(it)
    }
    if (c > letters.length) c = letters.length
    var rng = _seededRng(Math.imul(dayNumber, 2654435761) ^ 0x9E3779B9)
    letters = _shuffle(letters, rng)
    var out = []
    for (var k = 0; k < c; k++) {
        var g = groups[letters[k]]
        out.push(g[Math.floor(rng() * g.length)])
    }
    return out
}

// The index items whose headword is exactly one of the strings in terms, in
// index (A-Z) order. A string that is not a headword is skipped.
function famousItems(index, terms) {
    var want = {}
    var list = terms || []
    for (var i = 0; i < list.length; i++) want["t:" + list[i]] = true
    var out = []
    var items = index ? index.items : []
    for (var k = 0; k < items.length; k++)
        if (want["t:" + items[k].term] === true) out.push(items[k])
    return out
}

function _rand(rng) {
    var r = typeof rng === "function" ? rng() : Math.random()
    if (typeof r !== "number" || r < 0 || r >= 1 || !isFinite(r)) r = 0
    return r
}

function pickRandom(items, rng) {
    if (!items || items.length === 0) return null
    return items[Math.floor(_rand(rng) * items.length)]
}

function _shuffle(list, rng) {
    var a = list.slice()
    for (var i = a.length - 1; i > 0; i--) {
        var j = Math.floor(_rand(rng) * (i + 1))
        var tmp = a[i]
        a[i] = a[j]
        a[j] = tmp
    }
    return a
}

// ---- Quiz: choices are full meanings from loaded shards, copied exactly, never invented.
// pool holds { id, term, meaning } for entries whose shard is loaded.

function playLine(it) {
    return String(it && it.meaning || "")
}

// { entry, choices: [{ text, correct, id }, ...] }. Exactly one correct,
// three distinct real meanings, rng injectable. Null if the pool is too small.
function playQuestion(pool, rng) {
    var list = pool || []
    if (list.length < 3) return null
    var prompt = pickRandom(list, rng)
    if (!prompt) return null
    var want = playLine(prompt)
    if (!want) return null
    var choices = [{ text: want, correct: true, id: prompt.id }]
    var order = _shuffle(list, rng)
    for (var j = 0; j < order.length && choices.length < 3; j++) {
        if (order[j].id === prompt.id) continue
        var t = playLine(order[j])
        if (!t || t === want) continue
        var dup = false
        for (var c = 0; c < choices.length; c++) if (choices[c].text === t) dup = true
        if (!dup) choices.push({ text: t, correct: false, id: order[j].id })
    }
    if (choices.length < 3) return null
    return { entry: prompt, choices: _shuffle(choices, rng) }
}

// ---- Shards

// File for a shard name from the index, or "" if the name is not defs-<letter>
// or defs-other. The panel builds an import from this string, so it must
// never carry a path, a quote or a dot.
function shardFile(name) {
    if (typeof name !== "string" || !SHARD_NAME.test(name)) return ""
    return "data/" + name + ".js"
}

function shardImportSource(file) {
    return 'import QtQuick; import "' + file + '" as SH; QtObject { readonly property var data: SH.DATA }'
}

function validShardData(data, name) {
    return !!(data && data.schemaVersion === 1 && data.kind === "defs"
        && data.shard === name && data.meanings && data.meanings.length === data.count
        && data.sources && data.sources.length === data.count)
}

// Detail view model: exactly the lemma, the language, one meaning and a source
// line, all ready to show. shard is the loaded shard data, or null when the
// shard is missing: the preview from the index still shows and the source line
// is empty.
function detailView(item, shard) {
    var text = shard ? shard.meanings[item.pos] : ""
    var src = shard ? shard.sources[item.pos] : ""
    var out = {
        term: item.term,
        language: item.langLabel,
        definition: text || item.line,
        source: src ? "Source: " + src : "",
        missing: !text
    }
    out.copyText = out.term + "\n" + out.definition + (out.source ? "\n" + out.source : "")
    return out
}
