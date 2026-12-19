# claude-sql: one PHP file behind Apache, on Cloud Run. Config comes from env (DB_SOCKET, DB_USER) and Secret Manager
# (CLAUDE_SQL_TOKEN, DB_PASS); nothing secret is baked into the image.
FROM php:8.3-apache
RUN docker-php-ext-install pdo_mysql \
 && a2enmod remoteip \
 && echo 'Listen ${PORT}' > /etc/apache2/ports.conf \
 && sed -i 's/<VirtualHost \*:80>/<VirtualHost *:${PORT}>/' /etc/apache2/sites-available/000-default.conf \
 && printf 'RemoteIPHeader X-Forwarded-For\nServerTokens Prod\nServerSignature Off\nPassEnv DB_SOCKET DB_USER DB_PASS CLAUDE_SQL_TOKEN\n' > /etc/apache2/conf-enabled/claude-sql.conf \
 && cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
 && printf 'expose_php = Off\nvariables_order = "EGPCS"\n' > "$PHP_INI_DIR/conf.d/claude-sql.ini"
ENV PORT=8080
COPY index.php /var/www/html/index.php
