#!/bin/bash
# 生成 PinShot 的固定签名证书，并存进 GitHub Secrets 供发布流程使用。只需运行一次。
# 用法: ./scripts/setup-signing.sh [--local]
#   --local 额外把证书导入本机登录钥匙串，让本地 ./build.sh 也用同一身份签名。
#
# 证书和密码保存在 ~/.pinshot-signing（不在仓库里）。重复运行会沿用已有证书，不会换新：
# 换证书 = 换身份，所有用户都得重新授权一次屏幕录制。
set -euo pipefail

REPO="999843/PinShot"
NAME="PinShot Signing"
DIR="$HOME/.pinshot-signing"
P12="$DIR/pinshot-signing.p12"
PASS="$DIR/password.txt"
OPENSSL=/usr/bin/openssl # Homebrew 的 OpenSSL 3 默认导出的 p12 格式，macOS 钥匙串读不了

umask 077

if [ -f "$P12" ] && [ -f "$PASS" ]; then
	echo "沿用已有证书: $P12"
elif [ -e "$DIR" ]; then
	echo "❌ $DIR 已存在但不完整，请先检查里面的内容，再决定是恢复备份还是移走重来" >&2
	exit 1
else
	tmp="$(mktemp -d)"
	trap 'rm -rf "$tmp"' EXIT
	cat > "$tmp/cert.cnf" <<-CNF
		[req]
		distinguished_name = dn
		x509_extensions = ext
		prompt = no
		[dn]
		CN = $NAME
		[ext]
		basicConstraints = critical, CA:false
		keyUsage = critical, digitalSignature
		extendedKeyUsage = critical, codeSigning
	CNF
	"$OPENSSL" rand -hex 24 > "$tmp/password.txt"
	"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
		-keyout "$tmp/key.pem" -out "$tmp/cert.pem"
	"$OPENSSL" pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
		-out "$tmp/cert.p12" -passout "file:$tmp/password.txt"
	mkdir "$DIR"
	mv "$tmp/cert.p12" "$P12"
	mv "$tmp/password.txt" "$PASS"
	echo "✅ 已生成证书: $P12"
fi

# 从标准输入传，避免证书和密码出现在进程参数里
base64 < "$P12" | gh secret set SIGNING_CERT_P12 --repo "$REPO"
tr -d '\n' < "$PASS" | gh secret set SIGNING_CERT_PASSWORD --repo "$REPO"

if [ "${1:-}" = "--local" ]; then
	if security find-identity -p codesigning | grep -qF "\"$NAME\""; then
		echo "本机钥匙串里已有「${NAME}」，跳过导入"
	else
		security import "$P12" -k "$HOME/Library/Keychains/login.keychain-db" \
			-P "$(cat "$PASS")" -T /usr/bin/codesign
	fi
fi

echo
echo "✅ 完成。请把 $DIR 整个目录备份到安全的地方（比如密码管理器），不要提交进仓库。"
