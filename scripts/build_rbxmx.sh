#!/usr/bin/env bash
# Builds dist/Plumb.rbxmx (a ModuleScript named Plumb) from src/Plumb.luau
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -q ']]>' src/Plumb.luau; then echo "src contains ']]>' which breaks CDATA" >&2; exit 1; fi
mkdir -p dist
{
  printf '%s\n' '<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">'
  printf '%s\n' '	<Item class="ModuleScript" referent="RBXPLUMB01">' '		<Properties>' '			<string name="Name">Plumb</string>'
  printf '%s' '			<ProtectedString name="Source"><![CDATA['
  cat src/Plumb.luau
  printf '%s\n' ']]></ProtectedString>' '		</Properties>' '	</Item>' '</roblox>'
} > dist/Plumb.rbxmx
echo "built dist/Plumb.rbxmx"
