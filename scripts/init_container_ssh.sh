#!/bin/bash
# 用途：在容器内安装并启动 OpenSSH，配置 root 密码登录和容器端口22。
# 执行位置：支持 yum 的 Linux 容器内，以 root 执行；以下命令从仓库根目录执行。
# 前提：可用软件源（缺 openssh-server 时）、设置密码和修改 /etc/ssh 的权限。
# 使用示例：
#   bash scripts/init_container_ssh.sh
# 首次交互输入并确认 root 密码；自动化可预先通过环境提供 ROOT_PASSWORD。
# 若需宿主机连接 bridge 容器，创建时先发布端口（本脚本不能新增 Docker 映射）：
#   IMAGE='your-local-ascend-image:tag'
#   AFD_HOME_NAME=my_afd bash scripts/create_container.sh "$IMAGE" my-afd port 2222:22
# 完成后从可达主机连接：
#   ssh root@192.0.2.10 -p 2222
# 示例 IP 需替换；host 网络下则使用宿主机实际监听端口，先确认22未被占用。
# 会改 root 密码、sshd_config、host key，并启用 root/密码认证；不支持 --help。
#
set -e

echo "========== Init SSH Service =========="


# =========================
# 1. 安装 openssh-server
# =========================

if ! command -v sshd >/dev/null 2>&1; then
    echo "[INFO] Installing openssh-server..."

    yum install -y openssh-server openssh-clients

else
    echo "[INFO] sshd already installed"
fi


# =========================
# 2. 设置 root 密码
# =========================

echo "[INFO] Configuring root password..."

if [ -z "${ROOT_PASSWORD}" ]; then

    echo "[INFO] ROOT_PASSWORD environment variable not found"

    read -s -p "Enter root password: " ROOT_PASSWORD
    echo ""

    read -s -p "Confirm root password: " ROOT_PASSWORD_CONFIRM
    echo ""

    if [ "${ROOT_PASSWORD}" != "${ROOT_PASSWORD_CONFIRM}" ]; then
        echo "[ERROR] Passwords do not match!"
        exit 1
    fi

else

    echo "[INFO] Using password from ROOT_PASSWORD environment variable"

fi


echo "root:${ROOT_PASSWORD}" | chpasswd


# =========================
# 3. 配置 sshd
# =========================

SSHD_CONFIG="/etc/ssh/sshd_config"

echo "[INFO] Configuring sshd..."


# 允许 root 登录
if grep -q "^PermitRootLogin" ${SSHD_CONFIG}; then
    sed -i 's/^PermitRootLogin.*/PermitRootLogin yes/' ${SSHD_CONFIG}
else
    echo "PermitRootLogin yes" >> ${SSHD_CONFIG}
fi


# 开启密码认证
if grep -q "^PasswordAuthentication" ${SSHD_CONFIG}; then
    sed -i 's/^PasswordAuthentication.*/PasswordAuthentication yes/' ${SSHD_CONFIG}
else
    echo "PasswordAuthentication yes" >> ${SSHD_CONFIG}
fi


# 设置 SSH 端口
if grep -q "^Port" ${SSHD_CONFIG}; then
    sed -i 's/^Port.*/Port 22/' ${SSHD_CONFIG}
else
    echo "Port 22" >> ${SSHD_CONFIG}
fi


# =========================
# 4. 创建 ssh runtime 目录
# =========================

echo "[INFO] Preparing ssh runtime directory..."

mkdir -p /run/sshd
chmod 755 /run/sshd


# =========================
# 5. 生成 host key
# =========================

echo "[INFO] Generating ssh host keys..."

ssh-keygen -A


# =========================
# 6. 检查 sshd 配置
# =========================

echo "[INFO] Checking sshd configuration..."

sshd -t


# =========================
# 7. 启动 sshd
# =========================

echo "[INFO] Checking SSH listener..."

if ss -lnt | grep -q ":22"; then

    echo "[INFO] SSH already listening on port 22"

else

    echo "[INFO] Starting sshd..."

    # Docker环境不要使用systemctl
    # 不使用 sshd -D &
    /usr/sbin/sshd

fi


# =========================
# 8. 检查状态
# =========================

echo "========== SSH Status =========="

ss -lntp | grep ":22" || true


echo ""

echo "========== SSH Ready =========="

echo "User: root"
echo "Password: configured"

echo ""

echo "Login example:"
echo "ssh root@<host-ip> -p <mapped-port>"
