; Text, data, logs and code (fileTypes.js) list DocDazi under "Open with". Their default app stays
; what it was; only Markdown is claimed, by fileAssociations in tauri.conf.json.
!define OPEN_WITH_PROGID "DocDazi.File"

!macro EACH_OPEN_WITH ACTION
  !insertmacro ${ACTION} "txt"
  !insertmacro ${ACTION} "text"
  !insertmacro ${ACTION} "csv"
  !insertmacro ${ACTION} "tsv"
  !insertmacro ${ACTION} "log"
  !insertmacro ${ACTION} "sql"
  !insertmacro ${ACTION} "psql"
  !insertmacro ${ACTION} "sh"
  !insertmacro ${ACTION} "bash"
  !insertmacro ${ACTION} "zsh"
  !insertmacro ${ACTION} "fish"
  !insertmacro ${ACTION} "command"
  !insertmacro ${ACTION} "json"
  !insertmacro ${ACTION} "jsonc"
  !insertmacro ${ACTION} "geojson"
  !insertmacro ${ACTION} "yaml"
  !insertmacro ${ACTION} "yml"
  !insertmacro ${ACTION} "toml"
  !insertmacro ${ACTION} "ini"
  !insertmacro ${ACTION} "conf"
  !insertmacro ${ACTION} "cfg"
  !insertmacro ${ACTION} "env"
  !insertmacro ${ACTION} "properties"
  !insertmacro ${ACTION} "xml"
  !insertmacro ${ACTION} "plist"
  !insertmacro ${ACTION} "svg"
  !insertmacro ${ACTION} "ipynb"
  !insertmacro ${ACTION} "py"
  !insertmacro ${ACTION} "rb"
  !insertmacro ${ACTION} "pl"
  !insertmacro ${ACTION} "r"
  !insertmacro ${ACTION} "js"
  !insertmacro ${ACTION} "mjs"
  !insertmacro ${ACTION} "cjs"
  !insertmacro ${ACTION} "jsx"
  !insertmacro ${ACTION} "ts"
  !insertmacro ${ACTION} "tsx"
  !insertmacro ${ACTION} "swift"
  !insertmacro ${ACTION} "go"
  !insertmacro ${ACTION} "rs"
  !insertmacro ${ACTION} "java"
  !insertmacro ${ACTION} "kt"
  !insertmacro ${ACTION} "kts"
  !insertmacro ${ACTION} "c"
  !insertmacro ${ACTION} "h"
  !insertmacro ${ACTION} "cpp"
  !insertmacro ${ACTION} "cc"
  !insertmacro ${ACTION} "hpp"
  !insertmacro ${ACTION} "m"
  !insertmacro ${ACTION} "cs"
  !insertmacro ${ACTION} "php"
  !insertmacro ${ACTION} "dart"
  !insertmacro ${ACTION} "scala"
  !insertmacro ${ACTION} "lua"
  !insertmacro ${ACTION} "ex"
  !insertmacro ${ACTION} "exs"
  !insertmacro ${ACTION} "css"
  !insertmacro ${ACTION} "scss"
  !insertmacro ${ACTION} "less"
  !insertmacro ${ACTION} "html"
  !insertmacro ${ACTION} "htm"
  !insertmacro ${ACTION} "vue"
  !insertmacro ${ACTION} "graphql"
  !insertmacro ${ACTION} "gql"
  !insertmacro ${ACTION} "diff"
  !insertmacro ${ACTION} "patch"
  !insertmacro ${ACTION} "ps1"
  !insertmacro ${ACTION} "nix"
  !insertmacro ${ACTION} "zig"
  !insertmacro ${ACTION} "jl"
!macroend

!macro ADD_OPEN_WITH EXT
  WriteRegNone SHCTX "Software\Classes\.${EXT}\OpenWithProgids" "${OPEN_WITH_PROGID}"
!macroend

!macro REMOVE_OPEN_WITH EXT
  DeleteRegValue SHCTX "Software\Classes\.${EXT}\OpenWithProgids" "${OPEN_WITH_PROGID}"
!macroend

; Tauri notes the previous default app of Markdown as "<name>_backup" and puts it back on removal.
; The name is the one in fileAssociations.
!define MARKDOWN_PROGID "Markdown document"

!macro EACH_MARKDOWN ACTION
  !insertmacro ${ACTION} "md"
  !insertmacro ${ACTION} "markdown"
  !insertmacro ${ACTION} "mdown"
  !insertmacro ${ACTION} "mkd"
!macroend

; Installing over an existing copy: without this, DocDazi itself would be noted as the previous app.
!macro RESTORE_PREVIOUS EXT
  ReadRegStr $R0 SHCTX "Software\Classes\.${EXT}" ""
  ${If} $R0 == "${MARKDOWN_PROGID}"
    ReadRegStr $R0 SHCTX "Software\Classes\.${EXT}" "${MARKDOWN_PROGID}_backup"
    WriteRegStr SHCTX "Software\Classes\.${EXT}" "" "$R0"
  ${EndIf}
!macroend

; An empty default would hide the one set for all users.
!macro FORGET_PREVIOUS EXT
  DeleteRegValue SHCTX "Software\Classes\.${EXT}" "${MARKDOWN_PROGID}_backup"
  ReadRegStr $R0 SHCTX "Software\Classes\.${EXT}" ""
  ${If} $R0 == ""
    DeleteRegValue SHCTX "Software\Classes\.${EXT}" ""
  ${EndIf}
!macroend

; Silent and passive installs do not note their language, and the uninstaller would ask for one.
!macro NOTE_LANGUAGE
  ReadRegStr $R0 "${MUI_LANGDLL_REGISTRY_ROOT}" "${MUI_LANGDLL_REGISTRY_KEY}" "${MUI_LANGDLL_REGISTRY_VALUENAME}"
  ${If} $R0 == ""
    WriteRegStr "${MUI_LANGDLL_REGISTRY_ROOT}" "${MUI_LANGDLL_REGISTRY_KEY}" "${MUI_LANGDLL_REGISTRY_VALUENAME}" $LANGUAGE
  ${EndIf}
!macroend

!macro NSIS_HOOK_PREINSTALL
  !insertmacro EACH_MARKDOWN RESTORE_PREVIOUS
!macroend

!macro NSIS_HOOK_POSTINSTALL
  !insertmacro NOTE_LANGUAGE
  WriteRegStr SHCTX "Software\Classes\${OPEN_WITH_PROGID}" "" "${PRODUCTNAME}"
  WriteRegStr SHCTX "Software\Classes\${OPEN_WITH_PROGID}\shell\open\command" "" '"$INSTDIR\${MAINBINARYNAME}.exe" "%1"'
  !insertmacro EACH_OPEN_WITH ADD_OPEN_WITH
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, i 0, i 0)'
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  !insertmacro EACH_MARKDOWN FORGET_PREVIOUS
  !insertmacro EACH_OPEN_WITH REMOVE_OPEN_WITH
  DeleteRegKey SHCTX "Software\Classes\${OPEN_WITH_PROGID}"
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, i 0, i 0)'
!macroend
