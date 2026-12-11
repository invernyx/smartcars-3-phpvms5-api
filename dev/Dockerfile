ARG PHP_VERSION=7.0
FROM php:${PHP_VERSION}-apache
RUN docker-php-ext-install pdo_mysql mysqli \
    && a2enmod rewrite \
    && sed -ri 's/AllowOverride None/AllowOverride All/g' /etc/apache2/apache2.conf
