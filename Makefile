APP_NAME := Penknife
BUILD_DIR := build
APP := $(BUILD_DIR)/Build/Products/Release/$(APP_NAME).app
INSTALL_DIR := /Applications
INSTALLED_APP := $(INSTALL_DIR)/$(APP_NAME).app

.PHONY: gen build test check-text package run install clean

# 根据 project.yml 生成 Xcode 工程文件
gen:
	xcodegen generate --quiet

# 编译出 build/Build/Products/Release/Penknife.app
build: gen
	xcodebuild -project $(APP_NAME).xcodeproj -scheme $(APP_NAME) -configuration Release \
		-derivedDataPath $(BUILD_DIR) -quiet build

# 逐个编译并运行 Tests 里的测试。每个测试文件开头的注释里写着自己的编译命令，这里直接取来用。
test:
	@mkdir -p $(BUILD_DIR)
	@set -e; for f in Tests/*.swift; do \
		echo "== $$f"; \
		cmd=$$(sed -n 's|^// \(swiftc .*\)$$|\1|p' "$$f"); \
		test -n "$$cmd" || { echo "没有找到编译命令"; exit 1; }; \
		bash -c "$$cmd"; \
	done; echo "全部通过"

# 检查界面文字有没有漏写英文，先编译再查
check-text: build
	python3 -I Tests/check-text.py $(BUILD_DIR)

# 打包给别人下载的安装包，放在 build/release
package: gen
	Config/package.sh

# 编译并启动
run: build
	open $(APP)

# 安装前请先退出 Penknife。确认安装副本完整后，只删除编译目录里的 .app，保留编译缓存。
install: build
	test -x "$(APP)/Contents/MacOS/$(APP_NAME)"
	test ! "$(APP)" -ef "$(INSTALLED_APP)"
	rm -rf "$(INSTALLED_APP)"
	ditto "$(APP)" "$(INSTALLED_APP)"
	diff -qr "$(APP)" "$(INSTALLED_APP)"
	rm -r "$(APP)"

clean:
	rm -rf $(BUILD_DIR) $(APP_NAME).xcodeproj
