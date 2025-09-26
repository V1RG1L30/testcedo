#!/bin/bash

# =============================================================================
# SCRIPT DE DEPLOY NA AZURE APP SERVICE - PENTESTHUB
# =============================================================================
# Este script faz o deploy do PentestHub na Azure App Service
# URL: https://apppentesthub.azurewebsites.net
# =============================================================================

set -e  # Parar em caso de erro

# Cores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configurações
APP_NAME="apppentesthub"
RESOURCE_GROUP="pentestHub-rg"
LOCATION="eastus"
MYSQL_SERVER="pentesthub-mysql"
MYSQL_DATABASE="pentestHub"
MYSQL_USER="pentesthub"
MYSQL_PASSWORD="PentestHub123!"
CONTAINER_REGISTRY="pentesthubregistry"

# Função para imprimir mensagens coloridas
print_status() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Função para verificar se Azure CLI está instalado
check_azure_cli() {
    if ! command -v az >/dev/null 2>&1; then
        print_error "Azure CLI não está instalado!"
        echo ""
        echo "Instale o Azure CLI:"
        echo "  curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash"
        exit 1
    fi
    
    print_success "Azure CLI está instalado"
}

# Função para fazer login na Azure
azure_login() {
    print_status "Fazendo login na Azure..."
    
    if ! az account show >/dev/null 2>&1; then
        print_status "Fazendo login na Azure..."
        az login
    else
        print_success "Já está logado na Azure"
    fi
}

# Função para criar resource group
create_resource_group() {
    print_status "Criando resource group: $RESOURCE_GROUP"
    
    if az group show --name "$RESOURCE_GROUP" >/dev/null 2>&1; then
        print_warning "Resource group $RESOURCE_GROUP já existe"
    else
        az group create --name "$RESOURCE_GROUP" --location "$LOCATION"
        print_success "Resource group $RESOURCE_GROUP criado"
    fi
}

# Função para criar MySQL server
create_mysql_server() {
    print_status "Criando MySQL server: $MYSQL_SERVER"
    
    if az mysql server show --resource-group "$RESOURCE_GROUP" --name "$MYSQL_SERVER" >/dev/null 2>&1; then
        print_warning "MySQL server $MYSQL_SERVER já existe"
    else
        az mysql server create \
            --resource-group "$RESOURCE_GROUP" \
            --name "$MYSQL_SERVER" \
            --location "$LOCATION" \
            --admin-user "$MYSQL_USER" \
            --admin-password "$MYSQL_PASSWORD" \
            --sku-name B_Gen5_1 \
            --storage-size 20 \
            --version 8.0
        
        print_success "MySQL server $MYSQL_SERVER criado"
    fi
}

# Função para configurar MySQL server
configure_mysql_server() {
    print_status "Configurando MySQL server..."
    
    # Habilitar acesso público
    az mysql server firewall-rule create \
        --resource-group "$RESOURCE_GROUP" \
        --server "$MYSQL_SERVER" \
        --name "AllowAll" \
        --start-ip-address 0.0.0.0 \
        --end-ip-address 255.255.255.255 \
        --output none 2>/dev/null || print_warning "Regra de firewall já existe"
    
    # Habilitar SSL não obrigatório
    az mysql server configuration set \
        --resource-group "$RESOURCE_GROUP" \
        --server "$MYSQL_SERVER" \
        --name require_secure_transport \
        --value OFF \
        --output none 2>/dev/null || print_warning "Configuração SSL já existe"
    
    print_success "MySQL server configurado"
}

# Função para criar banco de dados
create_database() {
    print_status "Criando banco de dados: $MYSQL_DATABASE"
    
    az mysql db create \
        --resource-group "$RESOURCE_GROUP" \
        --server-name "$MYSQL_SERVER" \
        --name "$MYSQL_DATABASE" \
        --output none 2>/dev/null || print_warning "Banco de dados já existe"
    
    print_success "Banco de dados $MYSQL_DATABASE criado"
}

# Função para criar Container Registry
create_container_registry() {
    print_status "Criando Container Registry: $CONTAINER_REGISTRY"
    
    if az acr show --name "$CONTAINER_REGISTRY" --resource-group "$RESOURCE_GROUP" >/dev/null 2>&1; then
        print_warning "Container Registry $CONTAINER_REGISTRY já existe"
    else
        az acr create \
            --resource-group "$RESOURCE_GROUP" \
            --name "$CONTAINER_REGISTRY" \
            --sku Basic \
            --admin-enabled true \
            --output none
        
        print_success "Container Registry $CONTAINER_REGISTRY criado"
    fi
}

# Função para fazer login no Container Registry
login_container_registry() {
    print_status "Fazendo login no Container Registry..."
    
    az acr login --name "$CONTAINER_REGISTRY"
    print_success "Login no Container Registry realizado"
}

# Função para criar Dockerfile otimizado para App Service
create_dockerfile() {
    print_status "Criando Dockerfile otimizado para App Service..."
    
    cat > Dockerfile.appservice << 'EOF'
# Multi-stage build para Azure App Service
FROM node:18-alpine AS backend-builder

WORKDIR /app/backend
COPY backend/package*.json ./
RUN npm ci --only=production

FROM node:18-alpine AS frontend-builder

WORKDIR /app/frontend
COPY package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# Imagem final
FROM node:18-alpine

WORKDIR /app

# Instalar dependências do backend
COPY --from=backend-builder /app/backend/node_modules ./backend/node_modules
COPY backend/ ./backend/

# Instalar dependências do frontend
COPY --from=frontend-builder /app/frontend/node_modules ./node_modules
COPY --from=frontend-builder /app/frontend/build ./build

# Instalar PM2 para gerenciar processos
RUN npm install -g pm2

# Criar arquivo de configuração do PM2
RUN cat > ecosystem.config.js << 'EOL'
module.exports = {
  apps: [
    {
      name: 'backend',
      script: './backend/server.js',
      cwd: '/app',
      env: {
        NODE_ENV: 'production',
        PORT: 3001
      }
    },
    {
      name: 'frontend',
      script: 'serve',
      args: '-s build -l 3000',
      cwd: '/app',
      env: {
        NODE_ENV: 'production',
        PORT: 3000
      }
    }
  ]
};
EOL

# Instalar serve para servir o frontend
RUN npm install -g serve

# Expor portas
EXPOSE 3000 3001

# Comando para iniciar
CMD ["pm2-runtime", "start", "ecosystem.config.js"]
EOF

    print_success "Dockerfile.appservice criado"
}

# Função para fazer build e push da imagem
build_and_push_image() {
    local mysql_host="$MYSQL_SERVER.mysql.database.azure.com"
    
    print_status "Fazendo build da imagem Docker..."
    
    # Fazer build da imagem
    docker build -f Dockerfile.appservice -t "$CONTAINER_REGISTRY.azurecr.io/pentesthub:latest" .
    
    print_success "Imagem construída: $CONTAINER_REGISTRY.azurecr.io/pentesthub:latest"
    
    print_status "Fazendo push da imagem para Container Registry..."
    
    # Fazer push da imagem
    docker push "$CONTAINER_REGISTRY.azurecr.io/pentesthub:latest"
    
    print_success "Imagem enviada para Container Registry"
}

# Função para criar App Service Plan
create_app_service_plan() {
    print_status "Criando App Service Plan..."
    
    if az appservice plan show --resource-group "$RESOURCE_GROUP" --name "${APP_NAME}-plan" >/dev/null 2>&1; then
        print_warning "App Service Plan ${APP_NAME}-plan já existe"
    else
        az appservice plan create \
            --resource-group "$RESOURCE_GROUP" \
            --name "${APP_NAME}-plan" \
            --location "$LOCATION" \
            --sku B1 \
            --is-linux \
            --output none
        
        print_success "App Service Plan ${APP_NAME}-plan criado"
    fi
}

# Função para criar App Service
create_app_service() {
    local mysql_host="$MYSQL_SERVER.mysql.database.azure.com"
    
    print_status "Criando App Service: $APP_NAME"
    
    if az webapp show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" >/dev/null 2>&1; then
        print_warning "App Service $APP_NAME já existe"
    else
        az webapp create \
            --resource-group "$RESOURCE_GROUP" \
            --plan "${APP_NAME}-plan" \
            --name "$APP_NAME" \
            --deployment-container-image-name "$CONTAINER_REGISTRY.azurecr.io/pentesthub:latest" \
            --output none
        
        print_success "App Service $APP_NAME criado"
    fi
}

# Função para configurar App Service
configure_app_service() {
    local mysql_host="$MYSQL_SERVER.mysql.database.azure.com"
    
    print_status "Configurando App Service..."
    
    # Obter senha do registry
    local registry_password=$(az acr credential show --name "$CONTAINER_REGISTRY" --query passwords[0].value --output tsv)
    
    # Configurar variáveis de ambiente
    az webapp config appsettings set \
        --resource-group "$RESOURCE_GROUP" \
        --name "$APP_NAME" \
        --settings \
            WEBSITES_ENABLE_APP_SERVICE_STORAGE=false \
            DOCKER_REGISTRY_SERVER_URL="https://$CONTAINER_REGISTRY.azurecr.io" \
            DOCKER_REGISTRY_SERVER_USERNAME="$CONTAINER_REGISTRY" \
            DOCKER_REGISTRY_SERVER_PASSWORD="$registry_password" \
            NODE_ENV=production \
            PORT=3001 \
            DB_HOST="$mysql_host" \
            DB_PORT=3306 \
            DB_USER="$MYSQL_USER" \
            DB_PASSWORD="$MYSQL_PASSWORD" \
            DB_NAME="$MYSQL_DATABASE" \
            REACT_APP_API_URL="https://$APP_NAME.azurewebsites.net/api" \
        --output none
    
    # Configurar para usar container
    az webapp config set \
        --resource-group "$RESOURCE_GROUP" \
        --name "$APP_NAME" \
        --linux-fx-version "DOCKER|$CONTAINER_REGISTRY.azurecr.io/pentesthub:latest" \
        --output none
    
    # Configurar CORS
    az webapp cors add \
        --resource-group "$RESOURCE_GROUP" \
        --name "$APP_NAME" \
        --allowed-origins "*" \
        --output none
    
    print_success "App Service configurado"
}

# Função para configurar domínio personalizado
configure_custom_domain() {
    print_status "Configurando domínio personalizado..."
    
    # Verificar se o domínio está disponível
    if az webapp show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query "hostNames" --output tsv | grep -q "apppentesthub.azurewebsites.net"; then
        print_success "Domínio apppentesthub.azurewebsites.net já está configurado"
    else
        print_warning "O domínio apppentesthub.azurewebsites.net será configurado automaticamente pelo Azure"
    fi
}

# Função para testar a aplicação
test_application() {
    print_status "Testando aplicação..."
    
    # Aguardar aplicação iniciar
    sleep 30
    
    # Testar health check
    if curl -s "https://$APP_NAME.azurewebsites.net/api/health" >/dev/null 2>&1; then
        print_success "✅ Backend está respondendo"
    else
        print_warning "⚠️ Backend não está respondendo ainda"
    fi
    
    # Testar frontend
    if curl -s "https://$APP_NAME.azurewebsites.net" >/dev/null 2>&1; then
        print_success "✅ Frontend está respondendo"
    else
        print_warning "⚠️ Frontend não está respondendo ainda"
    fi
}

# Função para mostrar instruções finais
show_final_instructions() {
    echo ""
    echo "============================================================================="
    print_success "🎉 DEPLOY NA AZURE APP SERVICE CONCLUÍDO!"
    echo "============================================================================="
    echo ""
    echo "🌐 URLs de acesso:"
    echo "   Frontend: https://$APP_NAME.azurewebsites.net"
    echo "   Backend:  https://$APP_NAME.azurewebsites.net/api"
    echo "   Health:   https://$APP_NAME.azurewebsites.net/api/health"
    echo ""
    echo "🔐 Credenciais padrão:"
    echo "   Usuário: admin"
    echo "   Senha:   admin123"
    echo ""
    echo "🗄️ Banco de dados:"
    echo "   Servidor: $MYSQL_SERVER.mysql.database.azure.com"
    echo "   Database: $MYSQL_DATABASE"
    echo "   Usuário:  $MYSQL_USER"
    echo ""
    echo "📋 Comandos úteis:"
    echo ""
    echo "   Ver status da aplicação:"
    echo "   az webapp show --resource-group $RESOURCE_GROUP --name $APP_NAME"
    echo ""
    echo "   Ver logs:"
    echo "   az webapp log tail --resource-group $RESOURCE_GROUP --name $APP_NAME"
    echo ""
    echo "   Parar aplicação:"
    echo "   az webapp stop --resource-group $RESOURCE_GROUP --name $APP_NAME"
    echo ""
    echo "   Reiniciar aplicação:"
    echo "   az webapp restart --resource-group $RESOURCE_GROUP --name $APP_NAME"
    echo ""
    echo "   Atualizar aplicação:"
    echo "   az webapp restart --resource-group $RESOURCE_GROUP --name $APP_NAME"
    echo ""
    echo "   Conectar ao MySQL:"
    echo "   mysql -h $MYSQL_SERVER.mysql.database.azure.com -u $MYSQL_USER -p$MYSQL_PASSWORD $MYSQL_DATABASE"
    echo ""
    echo "============================================================================="
}

# Função principal
main() {
    echo "============================================================================="
    echo "🚀 DEPLOY NA AZURE APP SERVICE - PENTESTHUB"
    echo "============================================================================="
    echo ""
    echo "📋 Configurações:"
    echo "   App Name: $APP_NAME"
    echo "   URL: https://$APP_NAME.azurewebsites.net"
    echo "   Resource Group: $RESOURCE_GROUP"
    echo "   Location: $LOCATION"
    echo "   MySQL Server: $MYSQL_SERVER"
    echo "   Container Registry: $CONTAINER_REGISTRY"
    echo ""
    
    # Verificar dependências
    check_azure_cli
    
    # Fazer login
    azure_login
    
    # Criar recursos
    create_resource_group
    create_mysql_server
    configure_mysql_server
    create_database
    
    # Criar Container Registry
    create_container_registry
    login_container_registry
    
    # Criar Dockerfile e fazer build
    create_dockerfile
    build_and_push_image
    
    # Criar App Service
    create_app_service_plan
    create_app_service
    configure_app_service
    configure_custom_domain
    
    # Testar aplicação
    test_application
    
    # Mostrar instruções finais
    show_final_instructions
}

# Executar função principal
main "$@"