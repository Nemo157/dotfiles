hi clear
if exists("syntax_on")
    syntax reset
endif

let colors_name = "base24-eink2"

hi Normal          cterm=none          ctermbg=none    ctermfg=none
hi IncSearch       cterm=reverse                       ctermfg=none
hi Search          cterm=reverse                       ctermfg=none
hi MoreMsg         cterm=bold                          ctermfg=none
hi ModeMsg         cterm=bold                          ctermfg=none
hi Title           cterm=bold                          ctermfg=none
hi Visual          cterm=none                          ctermfg=3
hi VisualNOS       cterm=bold                          ctermfg=none
hi WarningMsg      cterm=standout                      ctermfg=none
hi WildMenu        cterm=standout                      ctermfg=none
hi DiffAdd         cterm=none          ctermbg=none    ctermfg=2
hi DiffChange      cterm=none          ctermbg=none    ctermfg=3
hi DiffDelete      cterm=none          ctermbg=none    ctermfg=1
hi DiffText        cterm=none          ctermbg=none    ctermfg=8
hi Type            cterm=none          ctermbg=none    ctermfg=none
hi Keyword         cterm=none          ctermbg=none    ctermfg=none
hi Number          cterm=none          ctermbg=none    ctermfg=none
hi Char            cterm=none          ctermbg=none    ctermfg=none
hi Format          cterm=none          ctermbg=none    ctermfg=none
hi Special         cterm=none          ctermbg=none    ctermfg=none
hi Constant        cterm=none          ctermbg=none    ctermfg=none
hi PreProc         cterm=none                          ctermfg=none
hi Directive       cterm=none          ctermbg=none    ctermfg=none
hi Conditional     cterm=none          ctermbg=none    ctermfg=none
hi Identifier      cterm=none          ctermbg=none    ctermfg=none
hi Statement       cterm=none          ctermbg=none    ctermfg=none
hi Ignore          cterm=bold                          ctermfg=none
hi String          cterm=none                          ctermfg=none
hi ErrorMsg        cterm=none          ctermbg=none    ctermfg=1
hi Error           cterm=none          ctermbg=none    ctermfg=1
hi SpellBad        cterm=none          ctermbg=none    ctermfg=1
hi SpellCap        cterm=none          ctermbg=none    ctermfg=3
hi Todo            cterm=none          ctermbg=none    ctermfg=3
hi MatchParen      cterm=none          ctermbg=3       ctermfg=none
hi CursorLine      cterm=none          ctermbg=18      ctermfg=none

hi Comment         cterm=none          ctermbg=none    ctermfg=20
hi Conceal         cterm=none          ctermbg=none    ctermfg=12
hi Func            cterm=none          ctermbg=11      ctermfg=8
hi SpecialKey      cterm=none          ctermbg=none    ctermfg=8
hi Folded          cterm=none          ctermbg=18      ctermfg=8
hi FoldColumn      cterm=none          ctermbg=18      ctermfg=8
hi LineNr          cterm=none          ctermbg=18      ctermfg=8
hi StatusLine      cterm=bold          ctermbg=18      ctermfg=8
hi StatusLineNC    cterm=none          ctermbg=18      ctermfg=8
hi VertSplit       cterm=none          ctermbg=18      ctermfg=8
hi ColorColumn     cterm=none          ctermbg=18      ctermfg=1
hi CursorLineNr    cterm=none          ctermbg=18      ctermfg=21
hi SignColumn      cterm=none          ctermbg=18      ctermfg=8

hi AleErrorSign    cterm=none          ctermbg=18      ctermfg=1
hi AleWarningSign  cterm=none          ctermbg=18      ctermfg=3

hi link SpecialComment Comment

" vim's defaults for these use the bright palette entries, which are
" greyscale here; reuse the diff colours instead
hi link Added DiffAdd
hi link Changed DiffChange
hi link Removed DiffDelete
