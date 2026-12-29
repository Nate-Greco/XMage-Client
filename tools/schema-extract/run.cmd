@echo off
setlocal
set "HERE=%~dp0"
set "LIB_DIR=%~1"
if "%LIB_DIR%"=="" (
  echo usage: run.cmd ^<server-lib-directory^> [output.json] [pinned-xmage-version] 1>&2
  exit /b 2
)
set "OUTPUT=%~2"
if "%OUTPUT%"=="" set "OUTPUT=%HERE%..\..\schema\xmage-wire.json"
set "VERSION=%~3"
if "%MVN%"=="" set "MVN=mvn"
set "JAVA=java"
if not "%JAVA_HOME%"=="" set "JAVA=%JAVA_HOME%\bin\java"
call "%MVN%" -q -B -f "%HERE%pom.xml" package || exit /b 1
if "%VERSION%"=="" (
  "%JAVA%" -jar "%HERE%target\xmage-schema-extract.jar" "%LIB_DIR%" "%OUTPUT%"
) else (
  "%JAVA%" -jar "%HERE%target\xmage-schema-extract.jar" "%LIB_DIR%" "%OUTPUT%" "%VERSION%"
)
