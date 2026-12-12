ARG PHP_VERSION=7.0
FROM php:${PHP_VERSION}-apache
RUN docker-php-ext-install pdo_mysql mysqli \
    && a2enmod rewrite \
    && sed -ri 's/AllowOverride None/AllowOverride All/g' /etc/apache2/apache2.conf
# The site sends no mail: phpVMS's mail() calls append each message to the log folder the checks read.
RUN printf '#!/bin/sh\n{ cat; printf "\\n-- end of message --\\n"; } >> /var/www/logs/mail.log\n' > /usr/local/bin/capture-mail \
    && chmod 755 /usr/local/bin/capture-mail \
    && echo 'sendmail_path = /usr/local/bin/capture-mail' > /usr/local/etc/php/conf.d/capture-mail.ini
# ZipArchive, which the auto-update needs. PHP 7.0's image is Debian stretch, whose archived packages no
# longer verify, so there it builds zlib (all PHP 7.0's bundled libzip needs) from a pinned source.
ARG ZLIB_VERSION=1.3.1
ARG ZLIB_SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
RUN set -e; \
    if grep -qs stretch /etc/apt/sources.list; then \
        cd /tmp; \
        curl -fsSLO "https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz"; \
        echo "${ZLIB_SHA256}  zlib-${ZLIB_VERSION}.tar.gz" | sha256sum -c -; \
        tar xzf "zlib-${ZLIB_VERSION}.tar.gz"; \
        cd "zlib-${ZLIB_VERSION}"; \
        ./configure --prefix=/usr/local >/dev/null; \
        make -s install >/dev/null; \
        cd /; \
        rm -rf /tmp/zlib-*; \
        docker-php-ext-configure zip --with-zlib-dir=/usr/local; \
    else \
        apt-get update; \
        apt-get install -y --no-install-recommends libzip-dev; \
        rm -rf /var/lib/apt/lists/*; \
    fi; \
    docker-php-ext-install zip
