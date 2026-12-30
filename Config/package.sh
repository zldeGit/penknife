#!/bin/bash
# 打包给别人下载的安装包：make package，结果是 build/release/Penknife-版本号.zip。
#
# 用一张自制证书签名，不需要付费的苹果开发者账号。所有版本用同一张证书，
# 系统才会把新版认作同一个应用，更新后不用重新授权，所以这张证书要保管好。
# 证书不在仓库里。没有它也能打包，会退回临时签名，只适合自己试用。
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/package/Build/Products/Release/Penknife.app
keychain="$HOME/Library/Keychains/penknife-release.keychain-db"

# 单独编译一份，不用自己的开发证书，并去掉调试信息。
# 否则程序里会带着电脑的用户名和路径，换签名后文件里也可能残留证书上的邮箱。
xcodebuild -project Penknife.xcodeproj -scheme Penknife -configuration Release -derivedDataPath build/package -quiet build \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all COPY_PHASE_STRIP=YES

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
out=build/release; stage=$(mktemp -d); mkdir -p "$out"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Penknife.app"

identity=-; options=()
if [ -f "$keychain" ]; then
  security unlock-keychain -p "$(security find-generic-password -s penknife-release-keychain -w)" "$keychain"
  identity=$(security find-certificate -c "Penknife Release" -Z "$keychain" | sed -n 's/^SHA-1 hash: //p' | head -1)
  options=(--keychain "$keychain")
else
  echo "没有找到发布证书，用临时签名"
fi
# 先签里面的后台程序，再签整个应用。
codesign --force --sign "$identity" ${options[@]+"${options[@]}"} "$stage/Penknife.app/Contents/Helpers/ToolboxSleep"
codesign --force --sign "$identity" ${options[@]+"${options[@]}"} "$stage/Penknife.app"
codesign --verify --deep --strict "$stage/Penknife.app"

# 发出去之前最后确认一遍，有残留就不打包。
if grep -raqE "Apple Development|/Users/|$(id -un)|[A-Za-z0-9._-]+@(qq|gmail|163|icloud)\.com" "$stage/Penknife.app"; then echo "安装包里有个人信息，停止打包"; exit 1; fi

zip="$out/Penknife-$version.zip"
ditto -c -k --keepParent "$stage/Penknife.app" "$zip"
(cd "$out" && shasum -a 256 "$(basename "$zip")" | tee "$(basename "$zip").sha256")
