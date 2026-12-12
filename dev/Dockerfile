ARG PHP_VERSION=7.0
FROM php:${PHP_VERSION}-apache
RUN docker-php-ext-install pdo_mysql mysqli \
    && a2enmod rewrite \
    && sed -ri 's/AllowOverride None/AllowOverride All/g' /etc/apache2/apache2.conf
# The site sends no mail: phpVMS's mail() calls append each message to the log folder the checks read.
RUN printf '#!/bin/sh\n{ cat; printf "\\n-- end of message --\\n"; } >> /var/www/logs/mail.log\n' > /usr/local/bin/capture-mail \
    && chmod 755 /usr/local/bin/capture-mail \
    && echo 'sendmail_path = /usr/local/bin/capture-mail' > /usr/local/etc/php/conf.d/capture-mail.ini
