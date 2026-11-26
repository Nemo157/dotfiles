" The runtime syntax declares no @Spell/@NoSpell cluster, in which case vim
" spell checks inside every syntax item, including the `JJ:` comments and any
" included diff. Defining an (empty) @Spell cluster makes only items that
" contain @Spell checked, i.e. none; `toplevel` keeps checking the plain
" description text outside any item.
syntax cluster Spell contains=NONE
syntax spell toplevel
