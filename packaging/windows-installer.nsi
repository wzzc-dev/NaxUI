Unicode true
!include "MUI2.nsh"
!include "FileFunc.nsh"

!ifndef APP_VERSION
  !error "APP_VERSION is required"
!endif
!ifndef APP_VERSION_4
  !error "APP_VERSION_4 is required"
!endif
!ifndef SOURCE_DIR
  !error "SOURCE_DIR is required"
!endif
!ifndef OUT_FILE
  !error "OUT_FILE is required"
!endif
!ifndef ICON_FILE
  !error "ICON_FILE is required"
!endif

Name "NaxUI"
OutFile "${OUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\NaxUI"
InstallDirRegKey HKCU "Software\NaxUI" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 32

VIProductVersion "${APP_VERSION_4}"
VIAddVersionKey "ProductName" "NaxUI"
VIAddVersionKey "CompanyName" "ZC Wang"
VIAddVersionKey "FileDescription" "NaxUI native runtime installer"
VIAddVersionKey "FileVersion" "${APP_VERSION}"
VIAddVersionKey "ProductVersion" "${APP_VERSION}"
VIAddVersionKey "LegalCopyright" "Copyright (c) 2026 ZC Wang. MIT licensed."

!define MUI_ICON "${ICON_FILE}"
!define MUI_UNICON "${ICON_FILE}"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\naxui-native.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Run NaxUI"

!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "NaxUI" SecMain
    SectionIn RO
    SetShellVarContext current

    SetOutPath "$INSTDIR"
    File "${SOURCE_DIR}\naxui-native.exe"
    File "${SOURCE_DIR}\BUILD_INFO"

    SetOutPath "$INSTDIR\docs"
    File "${SOURCE_DIR}\README.md"
    File "${SOURCE_DIR}\DESIGN.md"
    File "${SOURCE_DIR}\package.toml"
    File "${SOURCE_DIR}\LICENSE"

    WriteUninstaller "$INSTDIR\Uninstall.exe"

    CreateDirectory "$SMPROGRAMS\NaxUI"
    CreateShortcut "$SMPROGRAMS\NaxUI\NaxUI.lnk" "$INSTDIR\naxui-native.exe"
    CreateShortcut "$SMPROGRAMS\NaxUI\Uninstall NaxUI.lnk" "$INSTDIR\Uninstall.exe"

    WriteRegStr HKCU "Software\NaxUI" "InstallDir" "$INSTDIR"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "DisplayName" "NaxUI"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "DisplayVersion" "${APP_VERSION}"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "Publisher" "ZC Wang"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "DisplayIcon" "$INSTDIR\naxui-native.exe"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "NoModify" 1
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "NoRepair" 1

    ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
    IntFmt $0 "0x%08X" $0
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI" \
        "EstimatedSize" "$0"
SectionEnd

Section "Uninstall"
    SetShellVarContext current

    Delete "$SMPROGRAMS\NaxUI\NaxUI.lnk"
    Delete "$SMPROGRAMS\NaxUI\Uninstall NaxUI.lnk"
    RMDir "$SMPROGRAMS\NaxUI"

    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\NaxUI"
    DeleteRegKey HKCU "Software\NaxUI"

    Delete "$INSTDIR\naxui-native.exe"
    Delete "$INSTDIR\BUILD_INFO"
    Delete "$INSTDIR\docs\README.md"
    Delete "$INSTDIR\docs\DESIGN.md"
    Delete "$INSTDIR\docs\package.toml"
    Delete "$INSTDIR\docs\LICENSE"
    RMDir "$INSTDIR\docs"
    Delete "$INSTDIR\Uninstall.exe"
    RMDir "$INSTDIR"
SectionEnd
