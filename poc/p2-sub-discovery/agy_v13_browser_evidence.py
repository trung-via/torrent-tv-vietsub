"""Owner-only V13.1 browser acquisition evidence boundary (source candidate).

The native producer is a trusted Owner callback, not an AGY final JSON report.
It must collect actual MCP outcomes and independent fresh-download provenance,
bind the observed file to the requested verified media, and report measured
runtime/FPS when available on that file. No browser launch, provider I/O, polling, retry or cache write here.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import io
import json
import math
from pathlib import Path
import re
from typing import Callable
import urllib.parse
import zipfile

from agy_opensubtitles_acquisition import AgyEnglishUnavailable
from matcher import Media, preferred_media_release, parse_release
from opensubtitles import Asset, MAX_SUBTITLE_BYTES, SubtitleApiError, validate_timed_text

RECIPE_VERSION = "V13.6-MULTI-DETAIL-PROVENANCE-1"
# Retained byte-verification revision. Fresh-acquisition selection rules
# are deliberately not applied to already accepted receipts.
LEGACY_VERIFICATION_REVISION = "V13.5-FLAT-ADVISORY-2"
VERIFICATION_REVISION = "V13.6-MULTI-2"
MODEL = "gemini-4-neon-low"
THINKING_LEVEL = "low"
MAX_DOWNLOAD_BYTES = 6 * 1024 * 1024
os_hosts = {"www.opensubtitles.org", "opensubtitles.org"}

# Prompt retained from native BT26, with no fixture IDs, answers or paths.
RECIPE_V13_1 = "You are Hydrogen Low, Student Recipe V13.1, independently finding the English subtitle for the exact TorrServer release given below on OpenSubtitles.org via authorized ttv-browser MCP Chrome CDP 9555. No Teacher candidate IDs, answers or download links are provided. Use only list_pages, select_page, navigate_page, take_snapshot, click, fill, press_key, wait_for, evaluate_script; page-scoped calls must pass numeric pageId. Reuse only the authorized task tab. Start a fresh search from the ordinary https://www.opensubtitles.org/ search page, navigating there first if on a prior candidate detail or search result. Do not use the previous task's candidate as an answer. Use bounded visible DOM queries from the start; never dump whole DOM or subtitle text. Confirm current visible controls; observed selector hints only: #search_text, #search_submit, #bt-dwl-bt. Use visible search form title+year, select English if available; do not use arbitrary guessed search URLs. One compact read should identify search controls and current filters. Prefer compact evaluate_script reads and scoped ordinary DOM interaction with visible form controls; do not mix snapshot UIDs and CSS selectors. No read_file calls for snapshots; return small visible data directly. Avoid repeated reads. Use numeric pageId. HARD GATE: After search, verify the actual result page URL and visible heading show English-only results; selecting a language before submit does not prove it was applied. If results are mixed, follow the actual visible English filter link. Before ranking, read all relevant English candidate rows across pagination, return compact JSON {url,heading,page_title,total_english,count_scope,count_label,has_next,next_href,rows:[{href,lang,title,release,fps,badges,release_group,hi}]} on each filtered page. Read actual document.title verbatim as page_title. On this site filtered movie titles can end with English | N subtitles; use N only if that is actually present. If so set count_scope=filtered_results, count_label=the exact page_title, total_english=N. Otherwise report total_english=null, count_scope=unknown; never parse a site-wide counter. For each row read full release from visible release text or its actual title attribute, the FPS from its own date/FPS cell, badges from actual title/alt text, HI from actual hearing-impaired evidence, and release_group from the named release group (unknown if not explicit). Do not confuse a membership badge with a trusted-source badge or guess missing values, has_next means an actual enabled, visible forward page link for the SAME movie and English filter; exclude disabled buttons, unrelated navigation and page-wide Next labels. Return next_href as the actual resolved href if found, otherwise null. If the scoped result count matches the unique rows collected, do not follow unrelated pagination; if a genuine same-result next link contradicts the count, record the conflict rather than claim exhaustive coverage; lang is the actual row language or confirmed English-only list context. Do not truncate or guess counts. Only eligible English title/year rows may enter ranking. Treat row language flags flag en / en / eng / English as English only when consistent with the English-only filtered page. Prioritize correct movie/cut, measured runtime and FPS compatibility and actual trusted-source evidence over encoding resemblance, membership, download counts or uploader popularity. A trusted-source badge is supporting evidence, not proof of completeness. Choose the best evidenced compatible release. Compare other release families when useful; the number of inspected alternatives is not an acceptance condition. For each inspected detail return the actual runtime/FPS/notes and distinguish explicit evidence from unknown. If one has matching runtime, compatible cut/timing and reliable provenance while another has unknown runtime and merely closer encoding, prefer the former absent contradictory cut evidence. A RIFE interpolated ~30 FPS video may preserve original 23.976/24 FPS presentation timestamps; a nominal frame-rate difference is not itself proof of drift. Do not reject a candidate solely for nominal FPS or rescale timecodes without evidence. Never downgrade the stronger timeline/completeness evidence to meet latency targets. Do not select by a remembered candidate ID. If coverage cannot be established, report uncertainty rather than claim complete scan. For each inspected representative detail return compact JSON with url, candidate_id, title, btnVisible, fieldsetText, downloadHref (the actual href of visible ordinary #bt-dwl-bt), and downloaderChecked (boolean if the visible optional downloader checkbox exists, null if absent); read candidate-specific detail box (hint: visible download button's closest fieldset) for title/year/language, release notes including alternative supported releases, FPS, runtime, file type, visible download button and material comments in one query if practical. Check FPS/runtime against measured target metadata; unknown remains unknown. A WEB-DL and WEBRip may share a cut but the label alone proves nothing. Distinguish actual playback speed changes from frame interpolation or cadence changes. Consider progressive drift only when runtime, speed or measured timing supports it. Compare materially different runtimes and cut notes. Avoid repeatedly re-reading already confirmed pages; inspect additional candidates only when new evidence could change the choice. Distinguish exact filename/release from explicit compatible release note. Prefer completeness and timeline evidence over download count, file size or cue count alone; non-HI is a tiebreaker. Inspect next candidate only for material ambiguity or quality issue. Bind selected detail ID to the visible ordinary Download control #bt-dwl-bt, not Download (beta), preview, or downloader. If the optional installer/downloader checkbox is checked, use ordinary UI to uncheck it; do not modify site handlers or bypass restrictions. Recheck the selected ID, visible control, href and unchecked/absent downloader in the same final scoped evaluate_script action; if they match, activate that ordinary control once and return JSON {clicked:true,pageUrl,href,id,downloaderChecked}. If mismatched, do not click and report the reason. Stop browser actions after the click. A click does not establish a downloaded file. Do not guess URLs or endpoints, bypass restrictions, login, pay, or use alternate providers. Stop on denial or access block. Host independently verifies filtered-list coverage separately from fresh artifact and candidate-bound ordinary download, records actual tool events and exports BRAIN_RESULT.json and BRAIN_HANDOFF.json. Return DOWNLOAD_INITIATED after successful ordinary download action; only Host verifies file. Do not claim download success on a tool error. No file/shell calls to write reports. Aim for <=8 MCP outcomes and <=75s acquisition as targets only; never sacrifice correct match to speed. Return compact final JSON even on failure: status (DOWNLOAD_INITIATED, NO_PLAUSIBLE_CANDIDATE, ACCESS_BLOCKED, AUTH_REQUIRED, DOWNLOAD_FAILED, TOOL_UNAVAILABLE, UNKNOWN), observed_evidence, release_match (EXACT_METADATA, EVIDENCED_COMPATIBLE, UNKNOWN, CONFLICT), compatibility_uncertainties, actions (actual actions with ordinal, tool, purpose, result, error, decision), reusable_recipe (ordered brief steps without candidate IDs, local paths or subtitle text), recipe_codes (ordered array only from LIST_TASK_TAB, NAVIGATE_PROVIDER, QUERY_TITLE_YEAR, FILTER_ENGLISH, MATCH_RELEASE, CHECK_DETAIL, BIND_CANDIDATE, DOWNLOAD_ONCE, COMPACT_DOM, AVOID_REPEAT_SNAPSHOT, STOP_ON_DENIAL, MARK_UNKNOWN_METADATA, CHECK_TIMELINE, HOST_VERIFY_FILE, FINAL_REPORT), failures, improvements, usage if exposed. Report observations and evidence from this run only. Keep final JSON compact (roughly 1500-2500 characters if feasible); preserve decision and uncertainty. Concise operational decisions only; no hidden reasoning. No translation, TV or production effects. Input metadata: "
# Compact recipe; list coverage is observational, not an acceptance gate.
RECIPE_V13_4 = "Student Recipe V13.4 Compact. Find one compatible English subtitle for the exact film on OpenSubtitles.org using only the authorized ttv-browser MCP Chrome CDP 9555 tab. Use list_pages, select_page, navigate_page, evaluate_script, take_snapshot, click, fill, press_key, wait_for only; numeric pageId on page actions. No file/shell, guessed URLs, APIs, alternate providers, remembered candidate IDs, login/payment, or bypass. Stop on access denial. Aim <=8 outcomes and <=75s, not hard limits.\n\n1. List task tab once; start at ordinary https://www.opensubtitles.org/ search. One bounded DOM read of current visible search/filter controls (hints #search_text, #search_submit). Search dynamic title+year; select English if available. Verify actual result URL contains sublanguageid-eng and heading shows English. If mixed, follow actual visible English filter.\n2. Each actual result page: one compact evaluate_script returning {url,heading,page_title,total_english,count_scope,count_label,has_next,next_href,rows:[{href,lang,title,release,fps,badges,release_group,hi}]}. page_title is actual document.title; only its scoped \"English | N subtitles\" count qualifies: count_scope=filtered_results, count_label=page_title, total_english=N; else null/unknown. Read sufficient eligible English rows to select a compatible candidate; inspect further genuine pages only if useful; has_next means enabled visible forward link for this film/filter, next_href actual resolved href or null. Exclude unrelated/disabled navigation. Do not guess counts; incomplete coverage is permitted and reported, not a reason to stop. Read full release text/title attribute, actual row FPS, badge title/alt, explicit group and HI; unknown stays unknown. If a row language is blank, keep it blank; the verified English filter and the selected detail page's actual English title/language URL can corroborate it. Never invent a row language. No whole DOM/subtitle dumps or repeated reads.\n3. Rank by correct movie/year/cut, runtime/timing compatibility, completeness and trusted evidence, not encoding similarity, membership, popularity or count. Inspect strongest candidate with one bounded detail query: {url,candidate_id,title,btnVisible,fieldsetText,downloadHref,downloaderChecked}; fieldsetText from actual candidate-specific detail box around ordinary #bt-dwl-bt (release alternatives, runtime/FPS, language, notes, file type). downloaderChecked boolean or null if absent. Inspect other candidates only if material uncertainty changes choice. RIFE interpolated FPS can preserve timestamps; nominal FPS, WEB/BluRay, group, resolution or codec alone do not prove drift. Explicit cut/runtime conflict disqualifies; do not rescale without evidence. Prefer supported runtime/complete dialogue over unknown runtime with closer encoding; non-HI tiebreaker.\n4. Bind selected detail ID to visible ordinary Download #bt-dwl-bt (not beta/preview/installer). If optional downloader is checked, uncheck via ordinary UI. In final bounded evaluate_script recheck ID, visible ordinary href, checkbox false/null; click once and return {clicked:true,pageUrl,href,id,downloaderChecked}. Otherwise stop and report mismatch. Stop browser actions after click. Host independently verifies selected English row, candidate detail/click binding, fresh artifact and SRT; click alone is not download success.\n5. Return compact JSON: status (DOWNLOAD_INITIATED, NO_PLAUSIBLE_CANDIDATE, ACCESS_BLOCKED, AUTH_REQUIRED, DOWNLOAD_FAILED, TOOL_UNAVAILABLE, UNKNOWN), observed_evidence, release_match (EXACT_METADATA, EVIDENCED_COMPATIBLE, UNKNOWN, CONFLICT), compatibility_uncertainties, actions (ordinal, tool, purpose, result, error, decision), reusable_recipe, recipe_codes (LIST_TASK_TAB, NAVIGATE_PROVIDER, QUERY_TITLE_YEAR, FILTER_ENGLISH, MATCH_RELEASE, CHECK_DETAIL, BIND_CANDIDATE, DOWNLOAD_ONCE, COMPACT_DOM, AVOID_REPEAT_SNAPSHOT, STOP_ON_DENIAL, MARK_UNKNOWN_METADATA, CHECK_TIMELINE, HOST_VERIFY_FILE, FINAL_REPORT), failures, improvements, usage if exposed. Actual observations only; omit repeated narrative, no hidden reasoning, no extra tools for reporting. No translation, TV or production effects. Input metadata: "

# Prompt-only speed candidate. The independent verifier and retained cache revision are unchanged.
RECIPE_V13_5 = "Student Recipe V13.5 Fast. Find one compatible English SRT for the exact film on OpenSubtitles.org, using only authorized ttv-browser MCP CDP 9555. For every page-scoped tool, especially evaluate_script, explicitly pass the observed numeric pageId in its arguments even after select_page; reuse it while the task tab is valid, refresh only if the tab changes or its ID is invalid. Only list_pages, select_page, navigate_page, evaluate_script, take_snapshot, click, fill, press_key, wait_for. No guessed URLs, APIs, other providers, remembered IDs, file/shell, login/payment or bypass; stop on denial.\n\nFlexible fast path (aim 6-8 outcomes, 30-50s; not limits or a mandatory tool sequence; never trade correctness for speed):\n1. List the single task tab once; select_page only if needed. Coalesce independent reads on the same page when useful; do not reread confirmed data unless page state changes or material uncertainty remains. Navigate to ordinary https://www.opensubtitles.org/ only if not already on its search page. In one bounded evaluate_script, inspect actual visible search/filter controls (#search_text, #search_submit hints); if clear, fill title+year, select English and submit using ordinary UI in that same action. If unclear, inspect only what's missing.\n2. On actual result page, verify URL sublanguageid-eng and English heading; otherwise follow the visible English filter. One compact DOM read returns {url,heading,page_title,total_english,count_scope,count_label,has_next,next_href,rows:[{href,lang,title,release,fps,badges,release_group,hi}]}. Use actual document.title as page_title, scoped English | N subtitles only for filtered_results count, otherwise null/unknown; next_href actual enabled same-film/filter next link or null. Read sufficient eligible rows, full release text/title attribute, actual FPS/badges/group/HI; blank language stays blank. No exhaustive scan required. Further pages only for material uncertainty.\n3. Rank correct title/year/cut, runtime/timing and completeness ahead of encoding, membership or popularity. Navigate to strongest row's actual href. One detail read returns {url,candidate_id,title,btnVisible,fieldsetText,downloadHref,downloaderChecked} from actual ordinary #bt-dwl-bt candidate detail (release notes/alternatives, runtime/FPS, language, file type). Explicit runtime/cut conflict disqualifies; unknown remains unknown. RIFE interpolated FPS can preserve original timestamps; nominal FPS or encoding difference alone doesn't prove drift; no retiming. Inspect another only if it could change the choice; non-HI tiebreaker.\n4. Use ordinary UI to uncheck optional downloader if checked. In one final bounded evaluate_script recheck candidate ID, visible ordinary #bt-dwl-bt href, checkbox false/null; click once (not beta/preview/installer) and return {clicked:true,pageUrl,href,id,downloaderChecked}. Otherwise stop. Stop browser actions after click. Host verifies actual artifact, English, identity, candidate binding and timeline.\n5. Return ONLY compact JSON {status,release_match,compatibility_uncertainties}; status one of DOWNLOAD_INITIATED, NO_PLAUSIBLE_CANDIDATE, ACCESS_BLOCKED, AUTH_REQUIRED, DOWNLOAD_FAILED, TOOL_UNAVAILABLE, UNKNOWN; release_match EXACT_METADATA/EVIDENCED_COMPATIBLE/UNKNOWN/CONFLICT. Report actual observations only, brief uncertainty, no repeated action list, recipe, prose or extra reporting tools. Click is not download success. No translation or TV effects. Input metadata: "

RECIPE = "Student Recipe V13.6 Multi. Find one best compatible translatable SRT for the exact film on OpenSubtitles.org using the existing authorized ttv-browser MCP CDP 9555. For each page tool explicitly pass the observed numeric pageId even after select_page. Only list_pages, select_page, navigate_page, evaluate_script, take_snapshot, click, fill, press_key, wait_for. No guessed URLs, APIs, other providers, remembered IDs, file/shell, login/payment or bypass; stop on denial.\n\nFlexible fast path (aim 6-8 outcomes, 30-50s; not limits or a mandatory tool sequence; never trade correctness for speed):\n1. List task tab once; select_page only if needed. Coalesce independent reads; do not reread confirmed data unless page state changes. Navigate to the ordinary home search only if needed. Inspect visible controls; if clear, enter title/year, remove restrictive language filters, choose all available languages and submit using ordinary UI in that same action. Never build a search URL or navigate to an unobserved search path. If navigation returns an error, inspect the current tab once: continue if the expected results are visible; otherwise use the observed ordinary form or visible link once. Stop on denial; if still unsuccessful report TOOL_UNAVAILABLE, not a download or no-source result.\n2. Verify actual results are not English-only or otherwise restricted. Read sufficient observed rows across languages: {url,heading,page_title,has_next,next_href,rows:[{href,lang,language_code,title,release,fps,badges,release_group,hi}]}. Capture language label/code from visible metadata inside that candidate's own row, never a page flag or document locale. A candidate URL suffix only corroborates an observed language. Unknown stays unknown. No exhaustive scan; further pages only for material uncertainty. Existing downloaded Vietnamese remains a separate manual lane; choose a source for translation from non-Vietnamese candidates. No required preference for English.\n3. Rank exact film/year/episode/cut, runtime/timing and completeness over encoding, membership or popularity; Prefer a compatible regular (non-HI/SDH) subtitle over HI/SDH; original film language can break a tie. Inspect the strongest actual candidate href using the fixed compact read below. Keep its candidate-local language evidence separate from the document locale; never use a global flag. RIFE interpolated FPS may preserve original timestamps; no retiming. A matching filename alone is weak. If the leading candidate lacks cut/runtime/completeness evidence, compare one other plausible candidate with independent release or language evidence; use one more relevant visible results page if needed. Prefer evidence of a full-film match over an exact filename; a captioned clip or partial cut is not a full-film source. Do not guess completeness from popularity, size or language. If only filename-level evidence remains, return UNKNOWN, not NO_PLAUSIBLE_CANDIDATE. Explicit runtime/cut conflict is a selection concern, not a new post-download local quality gate.\n4. Bind the selected candidate's visible ordinary #bt-dwl-bt href; uncheck optional downloader via ordinary UI if needed. In final scoped action verify matching ID/href and checkbox false/null; click once (not beta/preview/installer) and return {clicked:true,pageUrl,href,id,downloaderChecked}. Stop browser actions after click. Host verifies actual artifact, language, candidate and timeline; click alone is not download success.\n5. Return ONLY compact JSON {status,release_match,compatibility_uncertainties}; status DOWNLOAD_INITIATED, NO_PLAUSIBLE_CANDIDATE, ACCESS_BLOCKED, AUTH_REQUIRED, DOWNLOAD_FAILED, TOOL_UNAVAILABLE, UNKNOWN. Report NO_PLAUSIBLE_CANDIDATE only after checking the available multilingual results, not just EN. release_match EXACT_METADATA/EVIDENCED_COMPATIBLE/UNKNOWN/CONFLICT. No extra reporting tools, translation or TV effects. Input metadata: "

# Reuse the existing compact evaluate_script detail read. Only an exact
# host-observed call to this source-owned function can supply the new shape.
# Never read a document/first-fieldset flag as subtitle metadata. Language
# flags/values count only within an explicitly labelled candidate field.
DETAIL_LANGUAGE_QUERY = "".join(line.strip() for line in r"""
() => {
const visible = n => n && n.getClientRects().length > 0 &&
  getComputedStyle(n).visibility === "visible";
const id = location.pathname.match(/\/subtitles\/(\d{1,18})(?:\/|$)/);
const b = document.getElementById("bt-dwl-bt");
const box = b && b.closest("fieldset");
if (!id || !visible(b) || !box || !b.href) return null;
const link = new URL(b.href);
if (link.protocol !== "https:" ||
    !["www.opensubtitles.org", "opensubtitles.org", "dl.opensubtitles.org"].includes(link.hostname) ||
    link.pathname.match(/\/(?:download\/sub|subtitleserve\/sub|subtitles)\/(\d{1,18})(?:\/|$)/)?.[1] !== id[1]) return null;
const slots = [...box.querySelectorAll('[data-field="subtitle-language"],[data-field="language"]')];
for (const label of box.querySelectorAll("dt,th")) {
  if (visible(label) && /^(?:subtitle )?language\s*:?$/i.test(label.innerText.trim())) {
    const value = label.nextElementSibling;
    if (value && ((label.tagName === "DT" && value.tagName === "DD") ||
                  (label.tagName === "TH" && value.tagName === "TD"))) slots.push(value);
  }
}
const tags = new Set();
for (const slot of new Set(slots)) {
  if (!visible(slot)) continue;
  for (const n of [slot, ...slot.querySelectorAll("[data-language-code],.flag")]) {
    if (!visible(n)) continue;
    const flag = n.classList.contains("flag");
    for (const value of [n.getAttribute("data-language-code"), flag ? n.getAttribute("title") : null,
         flag ? n.getAttribute("alt") : null, n === slot ? n.innerText : null]) {
      const v = (value || "").trim();
      if (v && v.length <= 64) tags.add(v);
    }
    if (flag) for (const cls of n.classList)
      if (/^[a-z]{2,3}(?:-[a-z0-9]{2,8})?$/i.test(cls)) tags.add(cls);
  }
}
if (tags.size > 12) return null;
const checks = [...box.querySelectorAll('input[type="checkbox"]')].filter(visible);
return {url:location.href,candidate_id:id[1],title:document.title.slice(0,400),
  btnVisible:true,fieldsetText:box.innerText.slice(0,8192),downloadHref:link.href,
  downloaderChecked:checks.length === 1 ? checks[0].checked : null,
  candidate_languages:[...tags],document_locale:(document.documentElement.lang || "").trim().slice(0,64)};
}
""".splitlines())
DETAIL_LANGUAGE_QUERY_SHA256 = hashlib.sha256(DETAIL_LANGUAGE_QUERY.encode()).hexdigest()
_DETAIL_LANGUAGE_KEYS = {
    "url", "candidate_id", "title", "btnVisible", "fieldsetText", "downloadHref",
    "downloaderChecked", "candidate_languages", "document_locale",
}


@dataclass(frozen=True)
class HostPostClickDetail:
    """Owner-created verification read after a completed ordinary click."""
    click_event: int
    page_id: int
    document_epoch_ms: float
    detail: dict


def _fixed_detail_shape(d):
    return (type(d) is dict and set(d) == _DETAIL_LANGUAGE_KEYS
            and all(type(d[k]) is str and 0 < len(d[k]) <= cap for k, cap in (
                ("url", 2048), ("candidate_id", 18),
                ("fieldsetText", 8192), ("downloadHref", 2048)))
            and type(d["title"]) is str and len(d["title"]) <= 400
            and d["btnVisible"] is True
            and (d["downloaderChecked"] is None or type(d["downloaderChecked"]) is bool)
            and type(d["document_locale"]) is str and len(d["document_locale"]) <= 64
            and type(d["candidate_languages"]) is list and len(d["candidate_languages"]) <= 12
            and all(type(v) is str and 0 < len(v) <= 64 for v in d["candidate_languages"]))


def filter_gate(outputs, artifacts, *, post_click=None):
    def url(v):
        if not isinstance(v,str) or not v:return None
        try:u=urllib.parse.urlsplit(urllib.parse.urljoin("https://www.opensubtitles.org/",v))
        except ValueError:return None
        return u if u.scheme=="https" and u.hostname in (os_hosts|{"dl.opensubtitles.org"}) else None
    def sid(v):
        u=url(v)
        m=re.search(r"/(?:subtitles|download/sub|subtitleserve/sub)/(\d+)(?:/|$)",u.path) if u else None
        return m[1] if m else ""
    def lang_en(v):
        return isinstance(v,str) and " ".join(v.casefold().split()) in {"english","en","eng","flag en"}
    def language_tag(v):
        if not isinstance(v, str):
            return None
        tag = " ".join(v.casefold().split()).removeprefix("flag ").replace("_", "-")
        if tag in ("", "unknown", "null", "n/a"):
            return None
        names = {"english":"en","french":"fr","german":"de","spanish":"es",
                 "russian":"ru","japanese":"ja","korean":"ko","chinese":"zh",
                 "thai":"th","arabic":"ar","portuguese":"pt","italian":"it",
                 "vietnamese":"vi","dutch":"nl","polish":"pl","turkish":"tr",
                 "indonesian":"id","filipino":"fil","hindi":"hi",
                 "ukrainian":"uk","czech":"cs","swedish":"sv","croatian":"hr","bulgarian":"bg",
                 "simplified chinese":"zh-Hans","traditional chinese":"zh-Hant"}
        aliases = {"eng":"en","fra":"fr","fre":"fr","deu":"de","ger":"de",
                   "spa":"es","rus":"ru","jpn":"ja","kor":"ko","zho":"zh",
                   "chi":"zh","tha":"th","ara":"ar","por":"pt","ita":"it",
                   "vie":"vi","vn":"vi","nld":"nl","dut":"nl","pol":"pl",
                   "tur":"tr","ind":"id","hin":"hi","ukr":"uk","ces":"cs","hrv":"hr",
                   "cze":"cs","swe":"sv","bul":"bg","zh-hans":"zh-Hans","zh-hant":"zh-Hant",
                   "zh-cn":"zh-Hans","zh-sg":"zh-Hans","zhs":"zh-Hans","chs":"zh-Hans",
                   "zh-tw":"zh-Hant","zh-hk":"zh-Hant","zht":"zh-Hant","cht":"zh-Hant",
                   "pob":"pt-BR","pb":"pt-BR","pt-br":"pt-BR"}
        tag = names.get(tag, aliases.get(tag, tag))
        if re.fullmatch(r"[a-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,3}", tag):
            return tag
        return None

    def compatible_languages(langs):
        # A generic label (Chinese/Portuguese) and a matching explicit script
        # or locale are consistent. Conflicting distinct specifics stay held.
        return {tag for tag in langs if not any(other.startswith(tag+"-") for other in langs)}

    def observed_languages(d, href, *, listing=False, explicit=()):
        # Only candidate-bound observations, never AGY's terminal summary.
        fields = ("lang", "language", "language_code", "languageCode")
        if listing:
            fields += ("code",)
        langs = ({language_tag(d.get(k)) for k in fields} |
                 {language_tag(value) for value in explicit}) - {None}
        u = url(href)
        if u and re.search(r"/subtitles/\d+/", u.path):
            tail = re.search(r"-(?:([a-z]{2,3})(?:-(hans|hant|cn|tw|hk|sg|br))?)/?$", u.path, re.I)
            if tail:
                slug = language_tag("-".join(x for x in tail.groups() if x))
                # A bare film-title suffix is not a language observation;
                # use slug only to corroborate/conflict with explicit metadata,
                # or for the legacy EN detail title below.
                if slug and langs:
                    langs.add(slug)
        return compatible_languages(langs)
    def english_detail(d):
        # First-party selected detail title + language-specific slug, not
        # a model's final claim. Only used with an English-filtered row.
        u=url(d.get("url"))
        return bool(u and u.hostname in os_hosts and
                    re.search(r"/subtitles/\d+/[^/]+-en/?$",u.path,re.I) and
                    isinstance(d.get("title"),str) and re.search(r"\benglish\b",d["title"],re.I))
    def docs(v):
        if isinstance(v,dict):return [v]
        if not isinstance(v,str):return []
        blocks=re.findall(r"(?s)\x60\x60\x60(?:json)?\s*(\{.*?\})\s*\x60\x60\x60",v) or [v.strip()]
        result=[]
        for block in blocks:
            try:x=json.loads(block)
            except (ValueError,TypeError):continue
            if isinstance(x,dict):result.append(x)
        return result
    def detail_release(d):
        # First-party English detail is an alternative identity observation,
        # not a second acquisition route or a model final assertion.
        title=re.sub(r"(?i)\s*(?:[-|]\s*)?(?:english subtitles?|subtitles? english)(?:\s*[-|]\s*opensubtitles(?:\.org)?)?\s*$","",d["title"]).strip()
        title=re.sub(r"(?i)^subtitles?\s+","",title).strip()
        identity=parse_release(title)
        if not identity.title:return ""
        if identity.year is not None:return title
        # Use explicit year metadata only; never substitute the requested year.
        text=d["fieldsetText"]
        years=set(re.findall(r"(?im)^\s*(?:(?:movie|release)\s+)?year\s*:\s*((?:19|20)\d{2})\s*$",text))
        if len(years)==1:return title+" "+next(iter(years))
        return title
    def post_detail_release(d):
        # Only this same-candidate host lane may use a whole visible fieldset
        # release line. No token joining, URL-less list, notes, or request
        # input. Keep a franchise colon as part of the film title.
        labels = [detail_release(d)]
        for line in set(d["fieldsetText"].splitlines()):
            line = line.strip()
            if not 4 <= len(line) <= 240:
                continue
            row = re.fullmatch(
                r"([^()\[\]{}<>]{1,150})\s+\(((?:19|20)\d{2})\)(?:\s+(.+))?", line)
            if not row:
                continue
            title, year, tail = row.groups()
            if tail is not None:
                descriptors = parse_release(tail)
                display_release = (
                    re.search(r"(?<!\w)(?:480|576|720|1080|1440|2160|4320)[pi](?!\w)",tail,re.I)
                    and re.search(r"(?<!\d)\d{1,2}:[0-5]\d:[0-5]\d(?!\d)",tail))
                if (re.search(r"\b(?:19|20)\d{2}\b",tail)
                        or not (descriptors.source or descriptors.codec or display_release)):
                    continue
            parsed = parse_release(line)
            if parsed.year == int(year) and parsed.title == parse_release(title).title:
                labels.append(line)
        consistent = {}
        for text in labels:
            parsed = parse_release(text)
            if parsed.title and parsed.year is not None:
                consistent.setdefault((parsed.title,parsed.year),[]).append(text)
        if not consistent:
            return ""  # No candidate-local title/year observed.
        return min(next(iter(consistent.values()))) if len(consistent)==1 else None

    located_rows={}
    groups={};details={};detail_text={};detail_releases={};clicks=[];selected_rows={}; detail_languages={};row_languages={};detail_conflicts={}; scoped_details={}; generic_details={}
    for out in outputs:
        if out.get("error") or out.get("tool")!="evaluate_script":continue
        documents = docs(out.get("output"))
        scope = out.get("host_detail_language")
        if scope is not None:
            # This is an outer Owner event field, not a tool-result assertion.
            # An exact script call never emits other/multiple result documents.
            if (not isinstance(scope, dict) or set(scope) != {"script_sha256", "page_id"}
                    or scope["script_sha256"] != DETAIL_LANGUAGE_QUERY_SHA256
                    or type(scope["page_id"]) is not int or scope["page_id"] != out.get("host_page_id")
                    or len(documents) != 1):
                continue
            d = documents[0]
            if not _fixed_detail_shape(d) or d["candidate_id"] != sid(d["url"]):
                continue
        for d in documents:
            # This shape identifies the selected pre-click detail only. An
            # unverified tool result never gets to assert candidate_languages.
            generic_detail = (scope is None and _fixed_detail_shape(d)
                              and d["candidate_id"] == sid(d["url"]))
            if scope is None and ("candidate_languages" in d or "document_locale" in d):
                if not generic_detail and not any(
                        k in d for k in ("lang", "language", "language_code", "languageCode")):
                    continue
            u=url(d.get("url"))
            event=out["event"]
            did=sid(d.get("url"))
            if (did and u and u.hostname in os_hosts
                    and re.search(r"/subtitles/\d+(?:/|$)", u.path)
                    and d.get("btnVisible") is True and isinstance(d.get("fieldsetText"),str)
                    and d["fieldsetText"] and sid(d.get("downloadHref"))==did):
                if generic_detail:
                    generic_details[(did,event)] = (out.get("host_page_id"), u.geturl(),
                                                    url(d["downloadHref"]).geturl(),
                                                    post_detail_release(d), d["fieldsetText"])
                    # No candidate language, release, or detail proof from this
                    # generic shape unless the independent later read matches.
                    continue
                details.setdefault(did,[]).append(event)
                detail_text[(did,event)]=d["fieldsetText"]
                if scope is not None:
                    scoped_details[(did,event)] = (
                        scope["page_id"], u.hostname, u.path.rstrip("/"), url(d["downloadHref"]).geturl())
                # The separately labelled document locale is never a language
                # observation. Preserve every legacy/row/candidate conflict.
                langs = observed_languages(d, d.get("url"),
                                           explicit=d["candidate_languages"] if scope is not None else ())
                if english_detail(d):
                    langs.add("en")
                if langs:
                    detail_languages[(did,event)] = langs
                    if isinstance(d.get("title"), str) and d["title"].strip():
                        detail_releases[(did,event)] = detail_release(d)
                if len(langs)>1:
                    detail_conflicts.setdefault(did,[]).append(event)
            if d.get("clicked") is True:
                cid=sid(d.get("pageUrl"))
                if cid and str(d.get("id"))==cid and sid(d.get("href"))==cid and "downloaderChecked" in d and d["downloaderChecked"] in (False,None):
                    clicks.append((cid,event,d["pageUrl"],out.get("host_page_id"),url(d["href"]).geturl(),
                                   d["downloaderChecked"] is False or d["downloaderChecked"] is None))
            if not u:continue
            heading=str(d.get("heading",""))
            filtered=bool(re.search(r"(?:^|/)sublanguageid-eng(?:/|$)",u.path) and re.search(r"\benglish\b",heading,re.I))
            total=d.get("total_english"); rows=d.get("rows"); nxt=d.get("has_next")
            # Row provenance is independent of page count/pagination reporting.
            # English language is a result property. A blank row field is
            # not a contradictory language when independent page evidence agrees.
            if u.hostname in os_hosts and re.search(r"(?:^|/)search(?:/|$)",u.path) and isinstance(rows,list):
                for row in rows:
                    if not isinstance(row,dict):continue
                    rid=sid(row.get("href"))
                    if not rid:continue
                    langs=observed_languages(row,row.get("href"),listing=True)
                    if filtered and langs:
                        langs.add("en")
                    if langs:
                        row_languages.setdefault(rid,[]).append((event,langs))
                    # Both observed listing formats carry the same release metadata.
                    # Keep both values so contradictions still fail the binding.
                    if langs or filtered:
                        for field in ("release", "rel"):
                            release = row.get(field)
                            if isinstance(release, str) and release.strip().casefold() not in ("", "unknown", "null"):
                                label = " ".join(release.casefold().split())
                                selected_rows.setdefault(rid, []).append((event,label,bool(langs)))
                                proof_url = url(row.get("href"))
                                proof_page = out.get("host_page_id")
                                if (type(proof_page) is int and proof_url.hostname in os_hosts
                                        and re.search(r"/subtitles/\d+(?:/|$)",proof_url.path)):
                                    located_rows.setdefault(rid,set()).add(
                                        (event,label,proof_page,proof_url.geturl()))
            if not filtered:continue
            if type(nxt) is not bool or not isinstance(rows,list) or not rows:continue
            found={sid(x.get("href")) for x in rows if isinstance(x,dict) and lang_en(x.get("lang"))}-{""}
            if len(found)!=len(rows):continue
            key=re.sub(r"/offset-\d+","",u.path)
            g=groups.setdefault(key,{"ids":set(),"totals":set(),"last":False,"events":[],"bad_count":False,"release_groups":{},"release_labels":{},"pagination_reports":[]})
            g["ids"].update(found);g["last"]|=not nxt;g["events"].append(event);g["pagination_reports"].append({"event":event,"path":u.path,"has_next":nxt,"next_href":d.get("next_href")})
            for row in rows:
                if isinstance(row,dict) and isinstance(row.get("release"),str) and row["release"].strip().casefold() not in ("","unknown","null"):
                    g["release_labels"][sid(row.get("href"))]=" ".join(row["release"].casefold().split())
                if isinstance(row,dict) and isinstance(row.get("release_group"),str) and row["release_group"].strip().casefold() not in ("","unknown","null"):
                    g["release_groups"][sid(row.get("href"))]=row["release_group"].strip().casefold()
            page_title=d.get("page_title")
            match=re.search(r"\bEnglish\s*\|\s*(\d+)\s+subtitles?\s*$",page_title,re.I) if isinstance(page_title,str) else None
            if type(total) is int and 0<total<=500 and match and int(match[1])==total and d.get("count_scope")=="filtered_results" and d.get("count_label")==page_title:g["totals"].add(total)
            else:g["bad_count"]=True
    count_matched=[g for g in groups.values() if not g["bad_count"] and g["totals"]=={len(g["ids"])}]
    def consistent_pages(g):
        # Count equality alone does not resolve contradictory pagination.
        # Require one terminal and a complete, acyclic observed next-link chain.
        pages={}
        for row in g["pagination_reports"]:
            path=row["path"]; nxt=row["has_next"]; href=row["next_href"]
            target=url(href) if href else None
            if nxt and (not target or target.path==path):
                return False
            if not nxt and href:
                return False
            edge=target.path if target else None
            if path in pages and pages[path]!=edge:
                return False
            pages[path]=edge
        targets={x for x in pages.values() if x is not None}
        if not targets.issubset(pages) or list(pages.values()).count(None)!=1:
            return False
        starts=set(pages)-targets
        if len(starts)!=1:
            return False
        current=next(iter(starts)); seen=set()
        while current is not None:
            if current in seen:
                return False
            seen.add(current);current=pages[current]
        return seen==set(pages)
    complete=[g for g in count_matched if g["last"] and consistent_pages(g)]
    count_ok=len(count_matched)==1
    list_ok=len(complete)==1
    chosen="";chosen_release="";chosen_page="";click_ok=False;selected_list_ok=False;compared_groups=0;compared_details=0;compared_labels=0;missing_group=0
    chosen_details=[]; release_rows={}; compared_ids=set()
    if len(clicks)==1:
        chosen,event,chosen_page,click_page_id,click_href,strict_click=clicks[0]
        matching=[g for g in groups.values() if chosen in g["ids"] and any(max(g["events"])<x<event for x in details.get(chosen,[]))]
        click_ok=len(matching)==1
        if click_ok:
            group=matching[0]
            selected_list_ok=any(group is g for g in complete)
            chosen_release=group["release_labels"].get(chosen,"")
            eligible={candidate for candidate,events in details.items() if candidate in group["ids"] and any(max(group["events"])<x<event for x in events)}
            chosen_details=[detail_text[(chosen,x)] for x in details[chosen] if max(group["events"])<x<event]
            release_rows={candidate:{"release":label,"group":group["release_groups"].get(candidate)} for candidate,label in group["release_labels"].items()}
            compared_ids=eligible
            compared_details=len(eligible)
            compared_groups=len({group["release_groups"][candidate] for candidate in eligible if candidate in group["release_groups"]})
            compared_labels=len({group["release_labels"][candidate] for candidate in eligible if candidate in group["release_labels"]})
            missing_group=len(eligible-set(group["release_groups"]))
    # Bind the chosen language evidence to an observed detail and ordinary click.
    # No exhaustive scan, total count, terminal page or unique search group required.
    click_ok=False;chosen_release="";chosen_details=[];chosen_language=None
    host_probe = None
    post_release = None
    ids={sid(x) for x in artifacts[0].get("candidate_refs",[])}-{""} if len(artifacts)==1 and artifacts[0].get("copied_to_job") is True else set()
    if len(clicks)==1:
        chosen,event,chosen_page,click_page_id,click_href,strict_click=clicks[0]
        rows=[(e,label,en) for e,label,en in selected_rows.get(chosen,[]) if e<event]
        labels={label for e,label,en in rows}
        observed = set().union(*(langs for e,langs in row_languages.get(chosen,[]) if e<event),
                               *(langs for (cid,e),langs in detail_languages.items() if cid==chosen and e<event))
        observed = compatible_languages(observed)
        from translator_gateway import valid_source_language
        click_url = url(chosen_page)
        exact_scopes = {w for (cid,e),w in scoped_details.items() if cid==chosen and e<event}
        scoped_match = (not exact_scopes or exact_scopes ==
                        {(click_page_id, click_url.hostname, click_url.path.rstrip("/"), click_href)})
        selected_generic = {g for (cid,e),g in generic_details.items() if cid==chosen and e<event}
        conflict = any(e<event for e in detail_conflicts.get(chosen,[]))
        # Supplement missing candidate detail, not a normal accepted detail.
        # Coherent row hints constrain the independent Host read; neither the
        # row alone nor a contradictory hint can establish a source.
        if (type(click_page_id) is int and strict_click and ids=={chosen} and scoped_match and not conflict
                and len(observed)<=1 and len(labels)<=1 and len(selected_generic)==1
                and not any(e<event for e in details.get(chosen,[]))
                and not any(out["event"]>event for out in outputs)):
            old_page, old_url, old_href, old_release, old_text = next(iter(selected_generic))
            page_scope = (click_page_id,click_url.geturl())
            pre_matches = ((old_page,old_url,old_href)==(*page_scope,click_href)
                           and old_release is not None)
            label = next(iter(labels)) if labels else ""
            row_locations = {(page,href) for e,text,page,href in located_rows.get(chosen,())
                             if e<event and text==label}
            # When the detail omits movie metadata, only the already
            # recognised row with the exact bound candidate URL/tab supplies
            # the identity. It still cannot supply candidate-local language.
            row_release = label if row_locations=={page_scope} else ""
            anchor = old_release or row_release
            identity = parse_release(anchor)
            hint = parse_release(label) if labels else None
            row_matches = (hint is None or
                           (hint.title.removeprefix("the "),hint.year)==
                           (identity.title.removeprefix("the "),identity.year))
            if pre_matches and identity.title and identity.year is not None and row_matches:
                host_probe = (event, click_page_id, click_url.geturl(), click_href, chosen)
                if (type(post_click) is HostPostClickDetail
                        and type(post_click.click_event) is int and type(post_click.page_id) is int
                        and (post_click.click_event,post_click.page_id)==host_probe[:2]
                        and type(post_click.document_epoch_ms) in (int,float)
                        and 0 < post_click.document_epoch_ms < 10**15
                        and _fixed_detail_shape(post_click.detail)):
                    d = post_click.detail
                    pu, ph = url(d["url"]), url(d["downloadHref"])
                    if (pu and ph and (pu.geturl(),ph.geturl(),d["candidate_id"]) == host_probe[2:]
                            and d["downloaderChecked"] in (False,None)):
                        proof_release = post_detail_release(d)
                        after = parse_release(proof_release or "")
                        post_matches = (
                            proof_release is not None and (
                                (identity.title.removeprefix("the "),identity.year)==
                                (after.title.removeprefix("the "),after.year)
                                or (not proof_release and bool(row_release))))
                        if post_matches:
                            post_languages = observed_languages(d,d["url"],explicit=d["candidate_languages"])
                            if (len(post_languages)==1
                                    and len(compatible_languages(observed | post_languages))==1):
                                observed = post_languages
                                post_release = anchor
                                post_texts = [old_text,d["fieldsetText"]]
        if (len(labels)<=1 and len(observed)==1 and scoped_match
                and not any(e<event for e in detail_conflicts.get(chosen,[]))):
            chosen_language=next(iter(observed))
            detail_events=[x for x in details.get(chosen,[]) if x<event]
            language_events=[x for x in detail_events if (chosen,x) in detail_languages]
            language_ok=valid_source_language(chosen_language)
            chosen_details=[detail_text[(chosen,x)] for x in detail_events]
            if post_release is not None:
                chosen_details.extend(post_texts)
            # List evidence is optional when the selected first-party detail
            # identifies the movie/language and binds the same ordinary download.
            # Still reject contradictory observed rows and explicit languages.
            if post_release is not None:
                chosen_release=post_release
            elif labels:
                chosen_release=next(iter(labels))
            else:
                observed={detail_releases[(chosen,x)] for x in language_events
                          if detail_releases.get((chosen,x))}
                identities={(parse_release(v).title.removeprefix("the "),parse_release(v).year)
                            for v in observed}
                if len(identities)==1:
                    chosen_release=sorted(observed)[0]
            click_ok=bool(chosen_details and language_ok and chosen_release)
    download_ok=bool(click_ok and ids=={chosen})
    return {"accepted":download_ok,"reason":("SELECTED_ENGLISH_AND_DOWNLOAD_BOUND" if chosen_language=="en" else "SELECTED_LANGUAGE_AND_DOWNLOAD_BOUND") if download_ok else "DOWNLOAD_UNVERIFIED" if click_ok else "SELECTED_CANDIDATE_UNBOUND","chosen_candidate":chosen,"chosen_language":chosen_language,"chosen_release":chosen_release,"chosen_page":chosen_page,"selected_list_verified":selected_list_ok,"english_list_verified":list_ok,"scoped_count_matches_unique_rows":count_ok,"pagination_terminal_verified":list_ok,"english_candidates":len(complete[0]["ids"]) if list_ok else 0,"english_rows_observed":len(next(iter(groups.values()))["ids"]) if len(groups)==1 else 0,"ordinary_click_bound":click_ok,"download_verified":download_ok,"host_post_click_probe":host_probe,"host_post_click_used":post_release is not None,"detail_candidates":len(details),"distinct_release_groups_compared":compared_groups,"candidate_details_compared_before_click":compared_details,"distinct_observed_release_labels_compared":compared_labels,"compared_candidates_missing_group":missing_group,"release_compatibility_verified":False,"chosen_detail_texts":chosen_details,"release_rows":release_rows,"compared_candidate_ids":sorted(compared_ids)}

class ConfirmedCandidateMismatch(AgyEnglishUnavailable):
    """A completed, independently bound candidate with conflicting evidence."""

    def __init__(self, candidate_id, source_sha256):
        super().__init__("AGY_EN_CONFIRMED_CANDIDATE_MISMATCH")
        self.candidate_id = candidate_id
        self.source_sha256 = source_sha256


@dataclass(frozen=True)
class BrowserRequest:
    media: Media
    model: str = MODEL
    thinking_level: str = THINKING_LEVEL
    excluded_candidate_id: str | None = None
    excluded_source_sha256: str | None = None

    def __post_init__(self):
        if self.excluded_candidate_id is not None and (
                type(self.excluded_candidate_id) is not str
                or re.fullmatch(r"[0-9]{1,18}", self.excluded_candidate_id) is None):
            raise ValueError("AGY_EN_EXCLUDED_CANDIDATE_INVALID")
        if (self.excluded_source_sha256 is not None and (
                self.excluded_candidate_id is None or type(self.excluded_source_sha256) is not str
                or re.fullmatch(r"[0-9a-f]{64}", self.excluded_source_sha256) is None)):
            raise ValueError("AGY_EN_EXCLUDED_SOURCE_INVALID")

    def prompt(self, *, duration_seconds: float | None, fps: float | None) -> str:
        if not _valid_probe(duration_seconds, fps) and (duration_seconds, fps) != (None, None):
            raise AgyEnglishUnavailable("AGY_EN_VIDEO_PROBE_REQUIRED")
        release = preferred_media_release(self.media)
        # Exact identity remains local. Only release hints reach AGY.
        recipe = RECIPE
        if self.excluded_candidate_id is not None:
            recipe = ("Start a fresh search. The following observed OpenSubtitles candidate ID was "
                      "rejected for this exact film: " + self.excluded_candidate_id
                      + ". Exclude it before ranking; never reopen or click it. If no other "
                      "plausible candidate exists, report NO_PLAUSIBLE_CANDIDATE.\n" + recipe)
        return recipe + json.dumps({
            "title": release.title, "year": release.year,
            "release": self.media.torrent_title or self.media.filename,
            "release_origin": "TORRSERVER_VERIFIED",
            "duration": duration_seconds, "duration_unit": "seconds",
            "fps": fps,
        }, ensure_ascii=True) + (
            "\nFor step 3 pass the following JSON string unchanged as evaluate_script Arguments.function, "
            "with the same observed numeric pageId. This detail’s candidate_languages can inform ranking; "
            "document_locale is not a subtitle language. The function only reads the detail. "
            "Use the existing separate ordinary Download action in step 4.\n"
            + json.dumps(DETAIL_LANGUAGE_QUERY)
        )


@dataclass(frozen=True)
class BrowserEvidence:
    """Produced from the Owner's observed job, never from model assertions."""
    media: Media
    duration_seconds: float | None
    fps: float | None
    outcomes: tuple[dict, ...]
    artifacts: tuple[dict, ...]
    download_bytes: bytes
    # True only if the native producer independently observed a fresh download
    # tied to its unique invocation; not a field supplied by the model.
    fresh_download_verified: bool
    # Set only by the Owner after the ordinary click and fresh artifact;
    # never an evaluate_script/model output or a prior-run reconstruction.
    host_post_click: HostPostClickDetail | None = None


NativeRunner = Callable[[BrowserRequest, Path], BrowserEvidence]


def _valid_probe(duration, fps):
    return (type(duration) in (int, float) and type(fps) in (int, float)
            and math.isfinite(duration) and math.isfinite(fps)
            and 0 < duration <= 86400 and 0 < fps <= 240)


def _subtitle_bytes(blob: bytes) -> bytes:
    if not isinstance(blob, bytes) or not 0 < len(blob) <= MAX_DOWNLOAD_BYTES:
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_MISSING_OR_UNSAFE")
    if blob.startswith(b"PK"):
        try:
            with zipfile.ZipFile(io.BytesIO(blob)) as z:
                members = [x for x in z.infolist() if not x.is_dir()]
                entries = [x for x in members if x.filename.lower().endswith(".srt")]
                if (len(members) > 100 or len(entries) != 1
                        or not 0 < entries[0].file_size <= MAX_SUBTITLE_BYTES
                        or entries[0].flag_bits & 1):
                    raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_AMBIGUOUS")
                # Read one bounded entry into memory; never extract paths.
                with z.open(entries[0]) as f:
                    return f.read(MAX_SUBTITLE_BYTES + 1)
        except (ValueError, RuntimeError, OSError, zipfile.BadZipFile, NotImplementedError):
            raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_INVALID") from None
    return blob


# Legacy Windows code pages are scoped to the independently observed source
# language; do not guess a Latin-1 decoding for every arbitrary byte stream.
# BOM-tagged UTF-16/32 is explicit. Existing UTF-8 bytes stay byte-identical.
_LEGACY_SRT_CODECS = {
    **dict.fromkeys(("en", "fr", "de", "es", "pt", "it", "nl", "sv", "da",
                     "no", "nb", "nn", "fi", "is", "id", "ms", "fil", "ca",
                     "eu", "gl", "af"), ("cp1252",)),
    **dict.fromkeys(("pl", "cs", "sk", "hu", "sl", "hr", "bs", "ro", "sq"),
                    ("cp1250",)),
    **dict.fromkeys(("ru", "uk", "be", "bg", "mk", "sr", "kk", "ky", "mn"),
                    ("cp1251",)),
    "el": ("cp1253",), "tr": ("cp1254",), "he": ("cp1255",),
    "ar": ("cp1256",), "fa": ("cp1256",), "ur": ("cp1256",),
    "et": ("cp1257",), "lv": ("cp1257",), "lt": ("cp1257",),
    "th": ("cp874",), "ja": ("cp932", "euc_jp"),
    "ko": ("cp949",), "zh-Hans": ("gb18030",), "zh-Hant": ("big5",),
    "zh": ("gb18030", "big5"),
}

def _normalize_external_srt(raw: bytes, language: str) -> tuple[bytes, str]:
    """Decode only a bounded source with strict, reversible conversion.

    A language-specific legacy codec is a compatibility default, not proof
    of the original encoding. Ambiguous distinct valid decodings fail safely.
    No replacement characters, retiming, cue repair or text normalization.
    """
    if not 0 < len(raw) <= MAX_SUBTITLE_BYTES:
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_TIMELINE_INVALID")
    try:
        raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        pass
    else:
        return raw, "utf-8"
    if raw.startswith((b"\xff\xfe\x00\x00", b"\x00\x00\xfe\xff")):
        codecs = ("utf-32-le",) if raw.startswith(b"\xff") else ("utf-32-be",)
        payload = raw[4:]
    elif raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        codecs = ("utf-16-le",) if raw.startswith(b"\xff") else ("utf-16-be",)
        payload = raw[2:]
    else:
        codecs = _LEGACY_SRT_CODECS.get(language,
                    _LEGACY_SRT_CODECS.get(language.split("-")[0], ()))
        payload = raw
    decoded = {}
    for codec in codecs:
        try:
            text = payload.decode(codec, errors="strict")
            if text.encode(codec, errors="strict") != payload:
                continue
            if any(ord(c) < 32 and c not in "\t\r\n" or 127 <= ord(c) <= 159
                   or c == "\ufffd" for c in text):
                continue
            candidate = text.encode("utf-8")
            validate_timed_text(candidate, "srt")
        except (UnicodeError, SubtitleApiError):
            continue
        decoded.setdefault(candidate, codec)
    if len(decoded) != 1:
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_ENCODING_UNSUPPORTED"
                                    if not decoded else "AGY_EN_ARTIFACT_ENCODING_AMBIGUOUS")
    return next(iter(decoded.items()))


def _check_selected_movie(media, release, detail_texts=()):
    """Report release-label title/year disagreement for advisory quality QA.

    The exact requested media and candidate/download identity are independently
    bound. Release labels alone cannot establish content identity or sync.
    """
    target = preferred_media_release(media)
    selected = parse_release(release)
    if (not target.title or not selected.title
            or target.title.removeprefix("the ") != selected.title.removeprefix("the ")):
        raise AgyEnglishUnavailable("AGY_EN_MEDIA_RELEASE_MISMATCH")
    if target.year is None or selected.year == target.year:
        return
    if selected.year is not None:
        raise AgyEnglishUnavailable("AGY_EN_MEDIA_RELEASE_MISMATCH")
    # Missing release year is not a conflict. Use only the already bound
    # candidate detail's explicit movie title/year, never the requested year.
    years = set()
    for text in detail_texts:
        for line in text.splitlines():
            # OpenSubtitles may put the observed full release after its
            # subtitle-description sentence, e.g. "... subtitles. Film.2026".
            # Parse only that delimited release, not arbitrary title substrings.
            for suffix in re.split(r"(?i)\bsubtitles\.\s*", line)[1:]:
                # Only match the complete target title at the beginning of
                # the observed release field, followed by an explicit year.
                title_pattern = r"[. _-]+".join(re.escape(word) for word in target.title.removeprefix("the ").split())
                year_match = re.match(r"(?i)^(?:the[. _-]+)?" + title_pattern + r"[. _-]+\(?((?:19|20)\d{2})\)?(?!\d)", suffix.strip())
                if year_match:
                    years.add(int(year_match[1]))
            # The candidate detail may render the title as a heading, a
            # labelled movie field, or a subtitle/download heading.
            line = re.sub(r"(?i)^\s*(?:(?:(?:movie|film)\s+)?(?:name|title)|movie|film)\s*:\s*", "", line.strip())
            line = re.sub(r"(?i)^(?:download\s+)?(?:english\s+)?subtitles?\s*(?:for\s+|of\s+|:\s*|\s+)", "", line)
            match = re.match(r"^(.+?)\s*(?:[-–—:|,]\s*)?[\[(]?\s*((?:19|20)\d{2})\s*[\])]?(?=\s|$|[.,:;|\-])", line)
            if match and parse_release(match[1].strip(" -–—:|,")).title.removeprefix("the ") == target.title.removeprefix("the "):
                years.add(int(match[2]))
    if years != {target.year}:
        raise AgyEnglishUnavailable("AGY_EN_MEDIA_RELEASE_MISMATCH")


def _check_selected_runtime(gate, duration):
    """Detect explicit runtime disagreement for advisory quality QA."""
    # Only labelled HH:MM:SS / minute metadata is interpretable. A minute
    # precision allowance avoids rejecting ordinary rounded site metadata.
    for text in gate["chosen_detail_texts"]:
        for match in re.finditer(r"(?im)^\s*(?:movie\s+)?(?:runtime|duration|length)\s*:\s*(\d{1,2}):([0-5]\d):([0-5]\d)\b", text):
            h,m,s=map(int,match.groups())
            if abs((h*3600+m*60+s)-duration)>60:
                raise AgyEnglishUnavailable("AGY_EN_EXPLICIT_RUNTIME_CONFLICT")
        for match in re.finditer(r"(?im)^\s*(?:movie\s+)?(?:runtime|duration|length)\s*:\s*(\d{1,4})\s*(?:minutes?|mins?)\b", text):
            if abs(int(match.group(1))*60-duration)>60:
                raise AgyEnglishUnavailable("AGY_EN_EXPLICIT_RUNTIME_CONFLICT")


def timeline_observation(contents, duration):
    """Measured subtitle span, not a dialogue-completeness verdict."""
    from opensubtitles import _milliseconds
    text = contents.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    starts=[]; ends=[]
    for block in re.split(r"\n[ \t]*\n", text.strip()):
        lines = [line.strip() for line in block.split("\n")]
        timing = next(line for line in lines[:2] if "-->" in line)
        left,right=timing.split("-->",1)
        starts.append(_milliseconds(left.strip(),"srt"))
        ends.append(_milliseconds(right.strip().split(" ",1)[0],"srt"))
    return {"first_cue_ms":min(starts),"last_cue_ms":max(ends),
            "cues":len(starts),"first_10m_cues":sum(t<600000 for t in starts),
            "timeline_span_fraction":(round((max(ends)-min(starts))/(duration*1000),6)
                                      if duration is not None else None),
            "dialogue_completeness":"UNVERIFIED","sync":"UNVERIFIED"}


def _obvious_opening_only_external(measured, duration):
    """A substantial opening extract cannot represent a long full-film request.

    Intentionally leave borderline/sparse timelines to normal review. Only use
    for a freshly bound full external download with measured video duration.
    """
    last_ms = measured["last_cue_ms"]
    duration_ms = duration * 1000
    return (duration_ms >= 90 * 60 * 1000
            and measured["first_cue_ms"] <= 5 * 60 * 1000
            and measured["cues"] >= 100
            and 10 * 60 * 1000 <= last_ms <= duration_ms * 0.30
            and duration_ms - last_ms >= 60 * 60 * 1000)


def verify_evidence(request: BrowserRequest, proof: BrowserEvidence, *, observation=None, reject_bound_conflict=False) -> Asset:
    if not isinstance(proof, BrowserEvidence) or proof.media != request.media:
        raise AgyEnglishUnavailable("AGY_EN_MEDIA_BINDING_MISMATCH")
    measured_probe = _valid_probe(proof.duration_seconds, proof.fps)
    if not measured_probe and (proof.duration_seconds, proof.fps) != (None, None):
        raise AgyEnglishUnavailable("AGY_EN_VIDEO_PROBE_REQUIRED")
    if (proof.fresh_download_verified is not True
            or not isinstance(proof.download_bytes, bytes)
            or not 0 < len(proof.download_bytes) <= MAX_DOWNLOAD_BYTES
            or len(proof.artifacts) != 1 or not isinstance(proof.artifacts[0], dict)):
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_UNVERIFIED")
    a = proof.artifacts[0]
    if (a.get("sha256") != hashlib.sha256(proof.download_bytes).hexdigest()
            or a.get("bytes") != len(proof.download_bytes)):
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_HASH_MISMATCH")
    try:
        gate = filter_gate(proof.outcomes, proof.artifacts, post_click=proof.host_post_click)
    except (TypeError, ValueError, KeyError, AttributeError):
        raise AgyEnglishUnavailable("AGY_EN_EVIDENCE_INVALID") from None
    if not gate["accepted"] or not gate["chosen_release"]:
        raise AgyEnglishUnavailable("AGY_EN_" + gate["reason"]
                                    if not gate["accepted"] else "AGY_EN_RELEASE_UNOBSERVED")
    if gate["chosen_candidate"] == request.excluded_candidate_id:
        raise AgyEnglishUnavailable("AGY_EN_EXCLUDED_CANDIDATE_SELECTED")
    # AGY owns selection. The independently bound English download remains
    # required; local metadata heuristics no longer veto the chosen artifact.
    raw_srt = _subtitle_bytes(proof.download_bytes)
    contents, encoding = _normalize_external_srt(raw_srt, gate["chosen_language"])
    try:
        count = validate_timed_text(contents, "srt")
    except SubtitleApiError:
        raise AgyEnglishUnavailable("AGY_EN_ARTIFACT_TIMELINE_INVALID") from None
    # Keep quality observations, not post-download acceptance gates.
    # Metadata warnings do not establish that the film is wrong or aligned.
    measured = timeline_observation(contents, proof.duration_seconds)
    warnings = [] if measured_probe else ["AGY_EN_VIDEO_METADATA_UNAVAILABLE"]
    checks = [(_check_selected_movie,
               (request.media, gate["chosen_release"], gate["chosen_detail_texts"]),
               "AGY_EN_MEDIA_RELEASE_MISMATCH")]
    if measured_probe:
        checks.append((_check_selected_runtime, (gate, proof.duration_seconds),
                       "AGY_EN_EXPLICIT_RUNTIME_CONFLICT"))
    for check, args, advisory in checks:
        try:
            check(*args)
        except AgyEnglishUnavailable as exc:
            if str(exc) != advisory:
                raise
            warnings.append(advisory)
    if measured_probe and measured["last_cue_ms"] > (proof.duration_seconds + 2) * 1000:
        warnings.append("AGY_EN_ARTIFACT_OVERRUN")
    if measured_probe and _obvious_opening_only_external(measured, proof.duration_seconds):
        warnings.append("AGY_EN_FULL_EXTERNAL_OPENING_ONLY")
    measured["quality_warnings"] = warnings
    measured["source_encoding"] = encoding
    measured["encoding_normalized"] = contents != raw_srt
    measured["raw_srt_sha256"] = hashlib.sha256(raw_srt).hexdigest()
    measured["normalized_srt_sha256"] = hashlib.sha256(contents).hexdigest()
    if measured["normalized_srt_sha256"] == request.excluded_source_sha256:
        raise AgyEnglishUnavailable("AGY_EN_EXCLUDED_SOURCE_SELECTED")
    if observation is not None:
        observation.update(measured)
    host_release_mismatch = (
        gate["host_post_click_used"] and "AGY_EN_MEDIA_RELEASE_MISMATCH" in warnings)
    if host_release_mismatch and not reject_bound_conflict:
        raise AgyEnglishUnavailable("AGY_EN_MEDIA_RELEASE_MISMATCH")
    if reject_bound_conflict:
        selected = parse_release(gate["chosen_release"])
        target = preferred_media_release(request.media)
        explicit_wrong_year = (selected.year is not None and target.year is not None
            and selected.year != target.year
            and selected.title.removeprefix("the ") == target.title.removeprefix("the "))
        # A loose release/title warning alone is not decisive. A separately
        # measured material overrun corroborates that this SRT cannot fit.
        release_mismatch_with_overrun = (
            measured_probe and "AGY_EN_MEDIA_RELEASE_MISMATCH" in warnings
            and measured["last_cue_ms"] - proof.duration_seconds * 1000 >= 60_000
        )
        if (host_release_mismatch or explicit_wrong_year or "AGY_EN_EXPLICIT_RUNTIME_CONFLICT" in warnings
                or "AGY_EN_FULL_EXTERNAL_OPENING_ONLY" in warnings
                or release_mismatch_with_overrun):
            raise ConfirmedCandidateMismatch(gate["chosen_candidate"],
                                             measured["normalized_srt_sha256"])
    # Preserve all cues and timings. A valid bound SRT is not sync proof.
    return Asset(0, gate["chosen_language"], "srt", contents, hashlib.sha256(contents).hexdigest(), count)


def make_v13_acquirer(runner: NativeRunner) -> Callable[[Media, Path], Asset]:
    """One injected native invocation; no fallback to API or second provider."""
    if not callable(runner):
        raise ValueError("AUTO_AGY_NATIVE_RUNNER_INVALID")

    def acquire(media: Media, cache_root: Path) -> Asset:
        request = BrowserRequest(media)
        return verify_evidence(request, runner(request, cache_root))

    acquire.native_v13 = True
    reconcile = getattr(runner, "reconcile_reset_pending", None)
    if callable(reconcile):
        acquire.reconcile_reset_pending = reconcile
    return acquire
